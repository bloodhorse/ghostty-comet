import AppKit
import QuartzCore

// A stand-in for Lightning's front, to test comet's half without ours (lightning docs/comet.md).
// Run it in a comet tab's shell: it connects to $COMET_SOCKET, says `up` for $COMET_SURFACE with a remote
// CAContext of its own, logs every line comet sends, and draws them, so a screenshot shows what arrived.
//   fake-front [--claims "shift+cmd+p,cmd+o,cmd+a,ctrl+o"] [--doc 3000] [--hang]
// Commands, one a line, into the fifo /tmp/comet-fake-front/<pid>.cmd (`latest` holds the newest pid):
//   doc H | scroll Y | caret X Y W H | cursor arrow|ibeam|pointer|crosshair | down | raw {json} | exit | hang
// `exit` leaves without a word (a crash, as comet sees it); `hang` stops reading the socket and the main
// loop, so only the pull-down chord gets the view back. Logs in /tmp/comet-fake-front/<pid>.log.

let dir = "/tmp/comet-fake-front"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let pid = getpid()
let logPath = "\(dir)/\(pid).log"
FileManager.default.createFile(atPath: logPath, contents: nil)
let logFile = FileHandle(forWritingAtPath: logPath)!
try? "\(pid)\n".write(toFile: "\(dir)/latest", atomically: true, encoding: .utf8)

func arg(_ k: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: k), i + 1 < a.count else { return nil }
    return a[i + 1]
}

func log(_ s: String) {
    logFile.write("\(String(format: "%.3f", CACurrentMediaTime())) \(s)\n".data(using: .utf8)!)
}

func tty(_ s: String) {
    FileHandle.standardOutput.write("\(s)\n".data(using: .utf8)!)
}

guard let sockPath = ProcessInfo.processInfo.environment["COMET_SOCKET"],
      let surface = ProcessInfo.processInfo.environment["COMET_SURFACE"] else {
    tty("fake-front: no COMET_SOCKET/COMET_SURFACE here: not a comet surface")
    exit(2)
}

NSApplication.shared.setActivationPolicy(.prohibited)
signal(SIGWINCH, SIG_IGN)
signal(SIGPIPE, SIG_IGN)
let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
signal(SIGHUP, SIG_IGN)
hup.setEventHandler { log("SIGHUP"); exit(0) }
hup.resume()

// MARK: the scene: a ground, the words that came, a strip that moves every beat, a sheet that scrolls

let ground = CGColor(srgbRed: 0x35 / 255.0, green: 0x37 / 255.0, blue: 0x56 / 255.0, alpha: 0.91)
final class Scene {
    let root = CALayer()
    let ground = CALayer()
    let sheet = CALayer()
    let text = CATextLayer()
    let bar = CALayer()
    let status = CATextLayer()
    var size = CGSize(width: 800, height: 600)
    var scale: CGFloat = 2
    var scrollY: CGFloat = 0
    var docH: CGFloat = 0
    var lines: [String] = []
    var n = 0
    var shown = true

    init() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.anchorPoint = .zero
        root.isGeometryFlipped = true
        root.masksToBounds = true
        for l in [ground, sheet, text, bar, status] as [CALayer] { l.anchorPoint = .zero; root.addSublayer(l) }
        self.ground.backgroundColor = fakeFrontGround
        // the sheet: a band every 100pt of the document, so a scroll shows
        sheet.backgroundColor = .clear
        for t in [text, status] {
            t.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            t.fontSize = 12
            t.isWrapped = true
            t.foregroundColor = CGColor(srgbRed: 0.85, green: 0.87, blue: 0.95, alpha: 1)
        }
        status.foregroundColor = CGColor(srgbRed: 1, green: 0.8, blue: 0.3, alpha: 1)
        bar.backgroundColor = CGColor(srgbRed: 0.33, green: 0.85, blue: 1, alpha: 1)
        CATransaction.commit()
    }

    func resize(_ s: CGSize, _ sc: CGFloat) {
        size = s
        scale = sc
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(origin: .zero, size: s)
        ground.frame = root.bounds
        text.contentsScale = sc
        status.contentsScale = sc
        text.frame = CGRect(x: 12, y: 30, width: s.width - 24, height: s.height - 70)
        status.frame = CGRect(x: 12, y: 8, width: s.width - 24, height: 18)
        CATransaction.commit()
        layoutSheet()
        draw()
    }

    func layoutSheet() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.sublayers?.forEach { $0.removeFromSuperlayer() }
        let h = max(docH, size.height)
        sheet.frame = CGRect(x: size.width - 40, y: -scrollY, width: 40, height: h)
        var y: CGFloat = 0
        var i = 0
        while y < h {
            let b = CALayer()
            b.anchorPoint = .zero
            b.frame = CGRect(x: 0, y: y, width: 40, height: 50)
            b.backgroundColor = i % 2 == 0 ? CGColor(srgbRed: 1, green: 0.4, blue: 0.6, alpha: 0.8) : CGColor(srgbRed: 0.4, green: 1, blue: 0.6, alpha: 0.8)
            sheet.addSublayer(b)
            y += 100
            i += 1
        }
        CATransaction.commit()
    }

    func scrollTo(_ y: CGFloat) {
        scrollY = y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.frame.origin.y = -y
        CATransaction.commit()
        draw()
    }

    func add(_ line: String) {
        lines.append(line)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        draw()
    }

    func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fit = max(1, Int((size.height - 70) / 15))
        text.string = lines.suffix(fit).joined(separator: "\n")
        status.string = "FAKE FRONT pid \(pid)  \(Int(size.width))x\(Int(size.height))@\(scale)  beat \(n)  scroll \(Int(scrollY))/\(Int(docH))  shown \(shown)"
        CATransaction.commit()
    }

    func tick() {
        guard shown else { return }
        n += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w: CGFloat = 120
        let x = CGFloat(n % 240) / 240 * max(0, size.width - w)
        bar.frame = CGRect(x: x, y: size.height - 22, width: w, height: 8)
        CATransaction.commit()
        if n % 30 == 0 { draw() }
    }
}
let fakeFrontGround = ground

guard let ctxClass = NSClassFromString("CAContext") as? NSObject.Type else { tty("no CAContext"); exit(1) }
let ctx = ctxClass.perform(NSSelectorFromString("remoteContextWithOptions:"), with: NSDictionary())!
    .takeUnretainedValue() as! NSObject
let scene = Scene()
ctx.setValue(scene.root, forKey: "layer")
CATransaction.flush()
let cid = (ctx.value(forKey: "contextId") as? NSNumber)?.uint32Value ?? 0

final class Beat: NSObject {
    @objc func tick(_ l: CADisplayLink) { scene.tick() }
}
let beat = Beat()
let link = NSScreen.main!.displayLink(target: beat, selector: #selector(Beat.tick))
link.add(to: .main, forMode: .common)

// MARK: the socket

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
_ = sockPath.withCString { p in
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: UnsafeRawBufferPointer(start: p, count: strlen(p) + 1)) }
}
let rc = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard rc == 0 else { tty("fake-front: connect \(sockPath): errno \(errno)"); exit(1) }

func send(_ obj: [String: Any]) {
    var d = try! JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
    d.append(0x0a)
    log("> \(String(decoding: d.dropLast(), as: UTF8.self))")
    _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
}

let claims = (arg("--claims") ?? "shift+cmd+p,cmd+o,cmd+a,ctrl+o").split(separator: ",").map(String.init)
send(["op": "up", "surface": surface, "context": cid, "claims": claims])
let docH = Double(arg("--doc") ?? "3000")!
send(["op": "doc", "height": docH])
scene.docH = CGFloat(docH)
tty("fake-front pid \(pid) up on surface \(surface), context \(cid), log \(logPath)")

var hanging = false
var pending = Data()
var pendingSize: [String: Any]?
let rsrc = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
rsrc.setEventHandler {
    var b = [UInt8](repeating: 0, count: 65536)
    let n = read(fd, &b, b.count)
    if n <= 0 { log("socket closed by comet"); tty("fake-front: comet hung up"); exit(0) }
    pending.append(b, count: n)
    while let nl = pending.firstIndex(of: 0x0a) {
        let line = pending[pending.startIndex..<nl]
        pending.removeSubrange(pending.startIndex...nl)
        let s = String(decoding: line, as: UTF8.self)
        log("< \(s)")
        guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let ev = o["ev"] as? String else { continue }
        switch ev {
        case "size": pendingSize = o; continue
        case "scroll": scene.scrollTo(CGFloat((o["y"] as? NSNumber)?.doubleValue ?? 0))
        case "shown": scene.shown = (o["on"] as? Bool) ?? true
        case "close", "quit":
            scene.add(s)
            log("leaving on \(ev)")
            // the session would end (close) or be let go (quit) here
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exit(0) }
        default: break
        }
        if ev != "mouse" || (o["kind"] as? String) != "move" { scene.add(s) }
    }
    // the newest size waiting wins
    if let sz = pendingSize {
        pendingSize = nil
        scene.resize(CGSize(width: (sz["w"] as! NSNumber).doubleValue, height: (sz["h"] as! NSNumber).doubleValue),
                     CGFloat((sz["scale"] as! NSNumber).doubleValue))
        scene.add(String(decoding: try! JSONSerialization.data(withJSONObject: sz), as: UTF8.self))
    }
    CATransaction.flush()
}
rsrc.resume()

// MARK: commands

let cmdPath = "\(dir)/\(pid).cmd"
unlink(cmdPath)
mkfifo(cmdPath, 0o600)
let cfd = open(cmdPath, O_RDWR | O_NONBLOCK)
let csrc = DispatchSource.makeReadSource(fileDescriptor: cfd, queue: .main)
var cpending = ""
csrc.setEventHandler {
    var b = [UInt8](repeating: 0, count: 4096)
    let n = read(cfd, &b, 4096)
    if n <= 0 { return }
    cpending += String(decoding: b[0..<n], as: UTF8.self)
    while let nl = cpending.firstIndex(of: "\n") {
        let line = String(cpending[..<nl])
        cpending = String(cpending[cpending.index(after: nl)...])
        command(line)
    }
}
csrc.resume()

func command(_ line: String) {
    log("cmd \(line)")
    let w = line.split(separator: " ", maxSplits: 1).map(String.init)
    let nums = (w.count > 1 ? w[1] : "").split(separator: " ").compactMap { Double($0) }
    switch w.first {
    case "doc":
        scene.docH = CGFloat(nums[0]); scene.layoutSheet(); send(["op": "doc", "height": nums[0]])
    case "scroll":
        scene.scrollTo(CGFloat(nums[0])); send(["op": "scroll", "y": nums[0]])
    case "caret":
        send(["op": "caret", "rect": nums])
    case "cursor":
        send(["op": "cursor", "shape": w.count > 1 ? w[1] : "arrow"])
    case "down":
        send(["op": "down"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { exit(0) }
    case "raw":
        let d = (w.count > 1 ? w[1] : "") + "\n"
        log("> \(w.count > 1 ? w[1] : "")")
        _ = d.withCString { write(fd, $0, strlen($0)) }
    case "exit":
        exit(0)
    case "hang":
        // stop the main loop: no reading, no drawing, the socket fills up on comet's side
        hanging = true
        log("hanging")
        while true { sleep(1000) }
    default:
        log("? \(line)")
    }
    CATransaction.flush()
}

if CommandLine.arguments.contains("--hang") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { command("hang") }
}

RunLoop.main.run()
