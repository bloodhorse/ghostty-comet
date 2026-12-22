#if canImport(AppKit)
import AppKit

// Lightning's second front: a windowless process in a tab's foreground draws into a remote CAContext and
// talks to comet over one unix socket per comet process, one JSON object a line each way. The words are
// in ~/tower/forge/lightning/docs/comet.md ("The socket and its words"); this file is the listener, the
// connections and the chords. The view itself is CometOverlay.swift.

/// The socket and everything up on it. Lives on the main thread.
final class CometFront {
    static let shared = CometFront()

    /// `$TMPDIR/comet-<pid>.sock`: runtime state out of syncthing, and a test copy has its own by itself.
    let path: String
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [ObjectIdentifier: CometConnection] = [:]
    private let surfaces = NSMapTable<NSString, Ghostty.SurfaceView>.strongToWeakObjects()
    private(set) var quitting = false

    /// Pulls a view down on comet's side alone, for a front that hangs. Free in comet's config and
    /// in bekh's chords (lily58-zmk docs/chords.txt holds only alt-esc, alt-shift-esc, ctrl-cmd-esc).
    static let pullDown = CometChord("shift+cmd+escape")!

    private init() {
        let tmp = NSTemporaryDirectory()
        path = (tmp as NSString).appendingPathComponent("comet-\(getpid()).sock")
        listen()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.terminate() }
    }

    func register(_ view: Ghostty.SurfaceView) {
        surfaces.setObject(view, forKey: view.id.uuidString.uppercased() as NSString)
    }

    // MARK: the listener

    private func listen() {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { NSLog("comet front: socket: \(errno)"); return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let ok = path.withCString { p -> Bool in
            let n = strlen(p)
            guard n < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: UnsafeRawBufferPointer(start: p, count: n + 1))
            }
            return true
        }
        guard ok else { NSLog("comet front: socket path too long: \(path)"); close(fd); return }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            NSLog("comet front: bind/listen \(path): \(errno)"); close(fd); return
        }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        listenFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in self?.accept() }
        src.resume()
        acceptSource = src
    }

    private func accept() {
        while true {
            let c = Darwin.accept(listenFD, nil, nil)
            if c < 0 { return }
            let conn = CometConnection(fd: c, front: self)
            connections[ObjectIdentifier(conn)] = conn
        }
    }

    fileprivate func gone(_ conn: CometConnection) {
        connections[ObjectIdentifier(conn)] = nil
    }

    fileprivate func surface(_ uuid: String) -> Ghostty.SurfaceView? {
        surfaces.object(forKey: uuid.uppercased() as NSString)
    }

    /// A surface on its way out (its view deinit, before the pty's hangup): `close` to its front.
    func surfaceClosing(_ id: UUID) {
        for c in connections.values where c.surfaceID == id { c.sendClose() }
    }

    /// Whether any terminal window still holds this surface: mounted, in an inline tab, or in a window that's
    /// only hidden (the app hidden, minimised, the quick terminal put away). A closed window is gone.
    static func isLive(_ view: Ghostty.SurfaceView) -> Bool {
        for w in NSApp.windows {
            guard let c = w.windowController as? BaseTerminalController else { continue }
            let held = c.surfaceTree.contains(view) ||
                ((c as? TerminalController)?.inlineTabs.contains { $0.tree.contains(view) } ?? false)
            guard held else { continue }
            if w.isVisible || w.isMiniaturized || NSApp.isHidden || c is QuickTerminalController { return true }
        }
        return false
    }

    /// ghostty's undo-timeout: how long a closed surface stays restorable with cmd+z.
    static var undoTimeout: TimeInterval {
        guard let d = (NSApp.delegate as? AppDelegate)?.ghostty.config.undoTimeout else { return 5 }
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    /// Comet quitting: every front lets go of its session. Written before the process ends and the
    /// ptys hang up; nothing after it.
    private func terminate() {
        quitting = true
        for c in connections.values { c.send(["ev": "quit"]) }
        for c in connections.values { c.flushBlocking(deadline: 0.2) }
        unlink(path)
    }
}

/// One front, one view: the connection closing is `down`.
final class CometConnection {
    let fd: Int32
    private weak var front: CometFront?
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeArmed = false
    private var inbox = Data()
    private var outbox = Data()
    private(set) var surfaceID: UUID?
    private(set) weak var surface: Ghostty.SurfaceView?
    private var overlay: CometOverlay?
    private(set) var claims: [CometChord] = []
    private var closed = false
    private var closeSent = false
    private var goneCheck: DispatchWorkItem?

    init(fd: Int32, front: CometFront) {
        self.fd = fd
        self.front = front
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        r.setEventHandler { [weak self] in self?.readable() }
        r.resume()
        readSource = r
        let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        w.setEventHandler { [weak self] in self?.drain() }
        writeSource = w
    }

    // MARK: reading

    private func readable() {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                inbox.append(buf, count: n)
                continue
            }
            if n == 0 || (errno != EAGAIN && errno != EINTR) { hangup(); return }
            break
        }
        while let nl = inbox.firstIndex(of: 0x0a) {
            let line = inbox[inbox.startIndex..<nl]
            inbox.removeSubrange(inbox.startIndex...nl)
            if closed { return }
            handle(Data(line))
        }
    }

    private func handle(_ line: Data) {
        guard !line.isEmpty else { return }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let op = obj["op"] as? String else {
            NSLog("comet front: bad line: \(String(decoding: line, as: UTF8.self))")
            return
        }
        // one connection is one view: before `up` only `up` means anything
        if op != "up" && overlay == nil { return }
        switch op {
        case "up": up(obj)
        case "doc": overlay?.setDocHeight(cg(obj["height"]))
        case "scroll": overlay?.setScroll(cg(obj["y"]))
        case "caret":
            if let r = obj["rect"] as? [Any], r.count == 4 {
                overlay?.caret = CGRect(x: cg(r[0]), y: cg(r[1]), width: cg(r[2]), height: cg(r[3]))
            }
        case "cursor": overlay?.setCursor(obj["shape"] as? String ?? "arrow")
        case "down": hangup()
        default: NSLog("comet front: unknown op \(op)")
        }
    }

    private func cg(_ v: Any?) -> CGFloat {
        (v as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    private func up(_ obj: [String: Any]) {
        guard overlay == nil else { return }
        guard let uuid = obj["surface"] as? String,
              let view = front?.surface(uuid),
              let cid = (obj["context"] as? NSNumber)?.uint32Value else {
            NSLog("comet front: up for no surface we have: \(obj["surface"] ?? "-")")
            hangup()
            return
        }
        // a surface shows one front at a time; the second goes away untouched
        if view.cometConnection != nil {
            NSLog("comet front: surface \(uuid) already has a view up")
            hangup()
            return
        }
        claims = (obj["claims"] as? [String] ?? []).compactMap { CometChord($0) }
        surfaceID = view.id
        surface = view
        let o = CometOverlay(contextId: cid, surface: view, connection: self)
        overlay = o
        view.cometRaise(self, overlay: o)
        o.announce()
    }

    /// The front's side gone (a quit, a crash, a kill, `down`), or comet pulling it down: the view
    /// comes down and the keys go back to the pty.
    func hangup() {
        guard !closed else { return }
        closed = true
        readSource?.cancel()
        readSource = nil
        writeSource?.cancel()
        if !writeArmed { writeSource?.resume() }
        writeSource = nil
        close(fd)
        if let surface, let overlay { surface.cometLower(overlay) }
        overlay = nil
        front?.gone(self)
    }

    // MARK: writing

    func send(_ obj: [String: Any]) {
        // after `quit` nothing more: the windows closing on the way out aren't news
        if front?.quitting == true, obj["ev"] as? String != "quit" { return }
        guard !closed, let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        outbox.append(d)
        outbox.append(0x0a)
        // a front that stopped reading for good: drop it rather than grow without end
        if outbox.count > 8 << 20 { hangup(); return }
        drain()
    }

    private func drain() {
        guard !closed else { return }
        while !outbox.isEmpty {
            let n = outbox.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { outbox.removeSubrange(0..<n); continue }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno == EAGAIN { break }
            hangup()
            return
        }
        if outbox.isEmpty && writeArmed { writeSource?.suspend(); writeArmed = false }
        if !outbox.isEmpty && !writeArmed { writeSource?.resume(); writeArmed = true }
    }

    /// At quit, the last words get a moment to leave before the process does.
    func flushBlocking(deadline: TimeInterval) {
        let end = Date().addingTimeInterval(deadline)
        while !closed && !outbox.isEmpty && Date() < end {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            _ = poll(&p, 1, 20)
            drain()
        }
    }

    /// `close`, once: from the gone check, or the surface's deinit as the fallback.
    func sendClose() {
        guard !closeSent, front?.quitting != true else { return }
        closeSent = true
        send(["ev": "close"])
    }

    /// The view left its window (a tab switched away, a split closed, the window closed). Once ghostty's undo
    /// window is over, a surface no terminal window holds is gone for good: `close`, whether or not anything
    /// still keeps the SurfaceView (and so its pty) alive.
    func scheduleGoneCheck() {
        goneCheck?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.closed, let s = self.surface else { return }
            if !CometFront.isLive(s) { self.sendClose() }
        }
        goneCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + CometFront.undoTimeout + 1, execute: item)
    }

    func claimed(_ e: NSEvent) -> Bool {
        claims.contains { $0.matches(e) }
    }

    // MARK: the keys' words

    /// The key-down the text input methods are running for: its `seq` rides on what they produce.
    private var seq = 0
    private(set) var interpreting: Int?

    /// A key down goes out first, with a new seq; `interpret` runs the IME for it under that seq.
    func keyDown(_ e: NSEvent, interpret: () -> Void) {
        downs.insert(e.keyCode)
        seq += 1
        let s = seq
        send(keyWords(e, down: true).merging(["seq": s]) { $1 })
        interpreting = s
        interpret()
        interpreting = nil
    }

    /// Key codes whose down went to the front: only their ups follow (a cmd+1 pressed in another tab lets go here).
    private var downs: Set<UInt16> = []

    /// The up of a key the front had down: true, it went out. False: comet's.
    func keyUp(_ e: NSEvent) -> Bool {
        guard downs.remove(e.keyCode) != nil else { return false }
        send(keyWords(e, down: false))
        return true
    }

    private func keyWords(_ e: NSEvent, down: Bool) -> [String: Any] {
        [
            "ev": "key", "down": down, "code": Int(e.keyCode), "chars": e.characters ?? "",
            "bare": e.charactersIgnoringModifiers ?? "", "mods": e.modifierFlags.rawValue,
            "repeat": down && e.isARepeat, "ts": e.timestamp,
        ]
    }

    func flags(_ e: NSEvent) {
        send(["ev": "flags", "mods": e.modifierFlags.rawValue, "ts": e.timestamp])
    }

    /// `text`, `marked`, `unmark`: with the seq of the key that made them; none outside a key (a click in
    /// the IME's candidates, dictation).
    func input(_ obj: [String: Any]) {
        var o = obj
        if let s = interpreting { o["seq"] = s }
        send(o)
    }

    func focus(_ on: Bool) {
        send(["ev": "focus", "on": on])
    }

    var overlayView: CometOverlay? { overlay }
}

/// A chord as the words spell it: `shift+cmd+p`, `ctrl+o`, `cmd+1`, `shift+enter`. Mods are
/// shift, ctrl, alt, cmd (and their other names); the key is a character or a named key. A key matches
/// by the character the layout types with no mods or by its US place, so a chord works under the
/// russian layout too.
struct CometChord {
    let mods: NSEvent.ModifierFlags
    let key: String

    init?(_ s: String) {
        var parts = s.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" is plus
        if parts.count >= 2, parts.last == "", parts[parts.count - 2] == "" {
            parts.removeLast(2)
            parts.append("+")
        }
        guard let k = parts.popLast(), !k.isEmpty else { return nil }
        var m: NSEvent.ModifierFlags = []
        for p in parts {
            switch p {
            case "shift": m.insert(.shift)
            case "ctrl", "control": m.insert(.control)
            case "alt", "opt", "option": m.insert(.option)
            case "cmd", "super", "command": m.insert(.command)
            default: return nil
            }
        }
        mods = m
        key = CometChord.aliases[k] ?? k
    }

    private static let aliases = [
        "return": "enter", "esc": "escape", "bs": "backspace", "del": "delete", "pgup": "pageup", "pgdn": "pagedown",
        "page_up": "pageup", "page_down": "pagedown", "arrowup": "up", "arrowdown": "down", "arrowleft": "left",
        "arrowright": "right",
    ]

    private static let named: [UInt16: String] = [
        36: "enter", 76: "enter", 48: "tab", 49: "space", 51: "backspace", 53: "escape", 117: "delete",
        123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
        103: "f11", 111: "f12",
    ]

    /// The ANSI board's places, for a layout that types something else there.
    private static let us: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w",
        14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j",
        39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 50: "`",
    ]

    static func mods(_ e: NSEvent) -> NSEvent.ModifierFlags {
        e.modifierFlags.intersection([.shift, .control, .option, .command])
    }

    func matches(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, CometChord.mods(e) == mods else { return false }
        if let n = CometChord.named[e.keyCode] { return n == key }
        if CometChord.us[e.keyCode] == key { return true }
        let plain = (e.characters(byApplyingModifiers: []) ?? "").lowercased()
        return plain == key
    }
}
#endif
