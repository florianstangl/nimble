import AppKit

/// Dezente Kachel mit den heutigen Bewegungswerten
@MainActor
final class MotionTileController {
    private let store: DockStore
    private var panel: DockPanel?
    private var view: MotionTileView?
    private var timer: Timer?

    init(store: DockStore) {
        self.store = store
    }

    func sync() {
        let cfg = store.config.tracker
        guard cfg.tileVisible && store.config.modules.motion else {
            panel?.orderOut(nil)
            timer?.invalidate()
            timer = nil
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        if let root = panel.contentView, let view {
            root.subviews.filter { $0 !== view }.forEach { $0.removeFromSuperview() }
            var style = store.config.globalStyle
            style.backgroundOpacity = min(style.backgroundOpacity, 0.85)   // etwas zurückhaltender
            let bg = DockBackgroundFactory.make(style: style, size: root.bounds.size)
            root.addSubview(bg, positioned: .below, relativeTo: view)
            let scrim = ScrimView(frame: root.bounds)
            scrim.autoresizingMask = [.width, .height]
            scrim.cornerRadius = CGFloat(style.cornerRadius)
            root.addSubview(scrim, positioned: .below, relativeTo: view)
        }
        if let x = cfg.tileX, let y = cfg.tileY,
           NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: x + 20, y: y - 20)) }) {
            if abs(panel.topLeft.x - x) > 0.5 || abs(panel.topLeft.y - y) > 0.5 {
                panel.setTopLeft(NSPoint(x: x, y: y))
            }
        } else if !panel.isVisible, let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setTopLeft(NSPoint(x: vf.maxX - panel.frame.width - 24, y: vf.minY + panel.frame.height + 24))
        }
        panel.orderFrontRegardless()
        view?.countKeys = cfg.countKeys
        view?.needsDisplay = true
        if timer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.view?.needsDisplay = true }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func makePanel() -> DockPanel {
        let size = NSSize(width: 300, height: 92)
        let panel = DockPanel(dockID: UUID())
        panel.setContentSize(size)
        panel.level = .floating
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        let v = MotionTileView(frame: root.bounds)
        v.autoresizingMask = [.width, .height]
        root.addSubview(v)
        panel.contentView = root
        view = v

        let menu = NSMenu()
        let open = NSMenuItem(title: "Bewegungs-Statistik öffnen …", action: #selector(MotionTileView.openStats(_:)), keyEquivalent: "")
        open.target = v
        menu.addItem(open)
        let hide = NSMenuItem(title: "Kachel ausblenden", action: #selector(MotionTileView.hideTile(_:)), keyEquivalent: "")
        hide.target = v
        menu.addItem(hide)
        v.menu = menu
        v.onHide = { [weak self] in self?.store.config.tracker.tileVisible = false }

        panel.onMoved = { [weak self] point in
            guard let self else { return }
            if self.store.config.tracker.tileX != Double(point.x) || self.store.config.tracker.tileY != Double(point.y) {
                self.store.config.tracker.tileX = Double(point.x)
                self.store.config.tracker.tileY = Double(point.y)
            }
        }
        return panel
    }
}

final class MotionTileView: NSView {
    var onHide: (@MainActor () -> Void)?
    var countKeys = true

    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didDrag = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc func hideTile(_ sender: Any?) { onHide?() }

    // Klick → Menü mit „Statistik öffnen“, Ziehen → Kachel verschieben
    override func mouseDown(with event: NSEvent) {
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartMouse, let origin = dragStartOrigin else { return }
        let now = NSEvent.mouseLocation
        if !didDrag && hypot(now.x - start.x, now.y - start.y) < 3 { return }
        didDrag = true
        window?.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStartMouse = nil }
        guard !didDrag, let menu else { return }
        menu.popUp(positioning: menu.items.first, at: convert(event.locationInWindow, from: nil), in: self)
    }
    @objc func openStats(_ sender: Any?) { AppActions.shared.openTracker?() }

    override func draw(_ dirtyRect: NSRect) {
        let today = InputTracker.shared.summary(for: .day).total
        let label = NSColor.labelColor
        let secondary = NSColor.secondaryLabelColor
        let green = NSColor(srgbRed: 0.22, green: 0.80, blue: 0.45, alpha: 1)

        text("HEUTE", at: NSPoint(x: 14, y: 9), size: 9, weight: .bold, color: secondary)
        let meters = FunMath.meters(today)
        text(FunMath.formatDistance(meters), at: NSPoint(x: 14, y: 22), size: 22, weight: .semibold, color: label, mono: true)
        text(FunMath.distanceComparison(meters), at: NSPoint(x: 14, y: 52), size: 10, weight: .regular, color: secondary)
        let kcal = String(format: "%.3f kcal", FunMath.kcal(today)).replacingOccurrences(of: ".", with: ",")
        text(kcal, at: NSPoint(x: 14, y: 68), size: 10, weight: .medium, color: green)

        // rechte Spalte: Klicks getrennt
        let x: CGFloat = 170
        var rows: [(String, String)] = [
            ("Links", "\(today.leftClicks)"),
            ("Rechts", "\(today.rightClicks)"),
            ("Mitte", "\(today.otherClicks)"),
            ("Scroll", FunMath.formatDistance(today.scrollMM / 1000))
        ]
        if countKeys { rows.append(("Tasten", "\(today.keys)")) }
        for (i, row) in rows.prefix(5).enumerated() {
            let y = 8 + CGFloat(i) * 15
            text(row.0, at: NSPoint(x: x, y: y), size: 10, weight: .regular, color: secondary)
            text(row.1, at: NSPoint(x: x + 52, y: y), size: 10, weight: .semibold, color: label, mono: true)
        }
    }

    private func text(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor, mono: Bool = false) {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]).draw(at: p)
    }
}
