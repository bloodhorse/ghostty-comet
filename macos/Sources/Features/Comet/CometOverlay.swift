#if canImport(AppKit)
import AppKit
import QuartzCore

// The view a front raises over its surface: a CALayerHost of the front's remote context pinned to the
// glass, and over it a port of Lightning's PageScroll (shell/PageScroll.swift, shell/ScrollFeel.swift): a
// blank document as tall as the front's `doc` in an NSScrollView, so apple's scroll physics stay in comet's
// process and only the offset crosses. It lives inside the surface's SurfaceScrollView, on top, clipped to it,
// so it rides wherever the surface goes (a split, a zoom, a tab switched away). The surface stays first
// responder: keys and text are SurfaceView_AppKit's, the pointer and the wheel are this view's.

private final class CometFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The document: it catches the pointer for the overlay. The wheel goes on up the chain to the scroll view.
private final class CometDocView: NSView {
    weak var overlay: CometOverlay?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) { overlay?.mouse("down", e, button: 0) }
    override func mouseDragged(with e: NSEvent) { overlay?.mouse("drag", e, button: 0) }
    override func mouseUp(with e: NSEvent) { overlay?.mouse("up", e, button: 0) }
    override func rightMouseDown(with e: NSEvent) { overlay?.mouse("down", e, button: 1) }
    override func rightMouseDragged(with e: NSEvent) { overlay?.mouse("drag", e, button: 1) }
    override func rightMouseUp(with e: NSEvent) { overlay?.mouse("up", e, button: 1) }
    override func otherMouseDown(with e: NSEvent) { overlay?.focusSurface() }
    override func otherMouseUp(with e: NSEvent) { overlay?.mouse("other_up", e, button: e.buttonNumber) }
    override func pressureChange(with e: NSEvent) { overlay?.pressure = Double(e.pressure) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// kitty's distances on apple's scroll view, as Lightning.app has them (ScrollFeel.swift's PageScrollView).
private final class CometScrollView: NSScrollView {
    var lineHeight: CGFloat = 31
    var wheelMultiplier: CGFloat = 5
    var wheelMinLines = 1

    static func wheelLines(_ dy: CGFloat, multiplier: CGFloat, minLines: Int) -> Int {
        let offset = dy * multiplier
        guard offset != 0 else { return 0 }
        var s = Int(offset.rounded())
        if minLines > 0 && abs(s) < minLines { s = offset > 0 ? minLines : -minLines }
        else if minLines < 0 { s = offset > 0 ? s - minLines : s + minLines }
        if s == 0 { s = offset > 0 ? 1 : -1 }
        return s
    }

    private func move(by dy: CGFloat) {
        let clip = contentView
        let maxY = max(0, (documentView?.frame.height ?? 0) - clip.bounds.height)
        let y = min(max(0, clip.bounds.origin.y - dy), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        reflectScrolledClipView(clip)
    }

    override func scrollWheel(with e: NSEvent) {
        if !e.hasPreciseScrollingDeltas {
            let s = Self.wheelLines(e.scrollingDeltaY, multiplier: wheelMultiplier, minLines: wheelMinLines)
            if s != 0 { move(by: CGFloat(s) * lineHeight) }
            return
        }
        super.scrollWheel(with: e)
    }
}

final class CometOverlay: NSView {
    private weak var surface: Ghostty.SurfaceView?
    private unowned let connection: CometConnection
    private let glass = CometFlippedView()
    private let layerHost: CALayer
    private let scroll = CometScrollView()
    private let doc = CometDocView()
    private var syncing = false
    private var observers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var lastSize: (CGFloat, CGFloat, CGFloat)?
    private var lastShown: Bool?
    /// Nothing goes out before `announce`: the first words after `up` are size, focus, shown, in that order.
    private var announced = false
    private var docHeight: CGFloat = 0
    private var tracking: NSTrackingArea?
    private var cursor: NSCursor = .arrow
    fileprivate var pressure: Double = -1

    /// The front's caret, view coords, points, top-left origin: where the IME's candidates go.
    var caret: CGRect?

    override var isFlipped: Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }

    init(contextId: UInt32, surface: Ghostty.SurfaceView, connection: CometConnection) {
        self.surface = surface
        self.connection = connection
        layerHost = (NSClassFromString("CALayerHost") as? CALayer.Type)?.init() ?? CALayer()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = .clear

        // the drawer's frame lands a beat after ours on a resize, and overhangs on a shrink: clip it
        glass.wantsLayer = true
        glass.layer?.masksToBounds = true
        glass.layer?.isGeometryFlipped = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layerHost.anchorPoint = .zero
        layerHost.frame = .zero
        layerHost.setValue(NSNumber(value: contextId), forKey: "contextId")
        glass.layer?.addSublayer(layerHost)
        CATransaction.commit()
        addSubview(glass)

        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.usesPredominantAxisScrolling = true
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .allowed
        scroll.contentView.drawsBackground = false
        doc.overlay = self
        scroll.documentView = doc
        scroll.documentCursor = cursor
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in self?.scrolled() })
        // macOS 26 puts a scroll pocket (an edge effect) over the content: none on our glass
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let self, let v = n.object as? NSView, v.className.contains("NSScrollPocket"),
                  self.scroll.subviews.contains(v) else { return }
            v.postsFrameChangedNotifications = false
            v.frame = .zero
            v.postsFrameChangedNotifications = true
        })
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Right after `up`: the size, the focus and whether it's on the glass.
    func announce() {
        announced = true
        lastSize = nil
        lastShown = nil
        sendSize()
        connection.send(["ev": "focus", "on": surface?.focused ?? false])
        updateShown()
    }

    // MARK: geometry

    override func layout() {
        super.layout()
        glass.frame = bounds
        scroll.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layerHost.frame = CGRect(origin: .zero, size: bounds.size)
        CATransaction.commit()
        syncDoc()
        sendSize()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sendSize()
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func sendSize() {
        guard announced else { return }
        let s = (bounds.width, bounds.height, scale)
        guard s.0 > 0, s.1 > 0 else { return }
        if let l = lastSize, l == s { return }
        lastSize = s
        connection.send(["ev": "size", "w": Double(s.0), "h": Double(s.1), "scale": Double(s.2)])
    }

    // MARK: the scroll

    func setDocHeight(_ h: CGFloat) {
        docHeight = h
        syncDoc()
    }

    private func syncDoc() {
        syncing = true
        let h = max(docHeight, bounds.height)
        if abs(doc.frame.height - h) > 0.5 || abs(doc.frame.width - bounds.width) > 0.5 {
            doc.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        }
        syncing = false
    }

    func setScroll(_ y: CGFloat) {
        syncing = true
        let maxY = max(0, doc.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        syncing = false
    }

    private func scrolled() {
        guard !syncing else { return }
        connection.send(["ev": "scroll", "y": Double(scroll.contentView.bounds.origin.y)])
    }

    // MARK: shown

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        guard let w = newWindow else { return }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) {
                [weak self] _ in self?.updateShown()
            })
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { connection.scheduleGoneCheck() }
        updateShown()
        sendSize()
    }

    override func viewDidHide() { super.viewDidHide(); updateShown() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateShown() }

    func updateShown() {
        guard announced else { return }
        var on = false
        if let w = window {
            on = w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor
        }
        if lastShown == on { return }
        lastShown = on
        connection.send(["ev": "shown", "on": on])
    }

    // MARK: the pointer

    func setCursor(_ shape: String) {
        switch shape {
        case "ibeam": cursor = .iBeam
        case "pointer": cursor = .pointingHand
        case "crosshair": cursor = .crosshair
        default: cursor = .arrow
        }
        scroll.documentCursor = cursor
        window?.invalidateCursorRects(for: doc)
        if let w = window, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) { cursor.set() }
    }

    func focusSurface() {
        guard let surface, let w = window, w.firstResponder !== surface else { return }
        w.makeFirstResponder(surface)
    }

    fileprivate func mouse(_ kind: String, _ e: NSEvent, button: Int) {
        if kind == "down" {
            focusSurface()
            pressure = -1
        }
        let p = convert(e.locationInWindow, from: nil)
        let clicks = (kind == "drag" || kind == "move" || kind == "exit") ? 0 : e.clickCount
        connection.send([
            "ev": "mouse", "kind": kind, "x": Double(p.x), "y": Double(p.y), "clicks": clicks, "button": button,
            "mods": e.modifierFlags.rawValue, "pressure": pressure, "ts": e.timestamp,
        ])
        if kind == "up" { pressure = -1 }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with e: NSEvent) {
        cursor.set()
        mouse("move", e, button: -1)
    }

    override func mouseEntered(with e: NSEvent) { cursor.set() }

    override func mouseExited(with e: NSEvent) { mouse("exit", e, button: -1) }

    // MARK: the IME

    /// The caret in screen coords for `firstRect`; the bottom-left corner when the front named none.
    func caretOnScreen() -> NSRect {
        let r = caret ?? CGRect(x: 0, y: max(0, bounds.height - 20), width: 0, height: 20)
        let inWindow = convert(r, to: nil)
        return window?.convertToScreen(inWindow) ?? inWindow
    }
}
#endif
