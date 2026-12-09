import AppKit
import ScreenCaptureKit

// MARK: - Bildschirmfoto auf eingefrorenem Bildschirm

/// Ein Standbild je Bildschirm, aufgenommen im Moment des Kürzels (Pixel in voller Auflösung)
struct FrozenScreen {
    let frame: CGRect          // Bildschirm in globalen Punkten (unten links)
    let image: CGImage

    /// Pixel je Punkt dieses Bildschirms
    var scale: CGFloat { CGFloat(image.width) / max(frame.width, 1) }

    /// Ausschnitt `rect` (globale Punkte) als Bild – Größe in Punkten, damit die Bildbearbeitung
    /// Retina-Aufnahmen wie gewohnt in halber Größe zeigt
    func crop(_ rect: CGRect) -> NSImage? {
        let r = rect.intersection(frame)
        guard r.width >= 1, r.height >= 1 else { return nil }
        let s = scale
        let px = CGRect(x: ((r.minX - frame.minX) * s).rounded(), y: ((frame.maxY - r.maxY) * s).rounded(),
                        width: (r.width * s).rounded(), height: (r.height * s).rounded())
        guard let cg = image.cropping(to: px) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / s, height: CGFloat(cg.height) / s))
    }
}

@MainActor
enum FrozenScreenshot {
    /// Standbilder aller Bildschirme. nil = keine Freigabe oder Aufnahme fehlgeschlagen.
    static func captureScreens() async -> [FrozenScreen]? {
        guard ScreenCapture.hasPermission,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        var result: [FrozenScreen] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let config = SCStreamConfiguration()
            config.width = Int(screen.frame.width * screen.backingScaleFactor)
            config.height = Int(screen.frame.height * screen.backingScaleFactor)
            config.showsCursor = false
            config.captureResolution = .best
            let filter = SCContentFilter(display: display, excludingWindows: [])
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
            result.append(FrozenScreen(frame: screen.frame, image: image))
        }
        return result.isEmpty ? nil : result
    }
}

/// Auswahl auf den Standbildern: Bereich aufziehen, Leertaste = Fenster wählen, esc = abbrechen.
/// Der Bildschirm bleibt so, wie er beim Drücken des Kürzels war (offene Menüs, Hover, Videos).
@MainActor
final class FrozenSelection {
    private static var current: FrozenSelection?

    let screens: [FrozenScreen]
    /// Fenster beim Einfrieren, vorderstes zuerst (globale Punkte unten links)
    let candidates: [CGRect]
    private let completion: @MainActor (NSImage?) -> Void
    private var windows: [NSWindow] = []
    private var keyMonitor: Any?

    /// Leertaste: Fenster statt Bereich
    var windowMode = false { didSet { redraw() } }
    var dragStart: CGPoint?
    var dragRect: CGRect? { didSet { redraw() } }
    var hoverWindow: CGRect? { didSet { if hoverWindow != oldValue { redraw() } } }
    var mouse: CGPoint = .zero

    init(screens: [FrozenScreen], candidates: [CGRect], completion: @escaping @MainActor (NSImage?) -> Void) {
        self.screens = screens
        self.candidates = candidates
        self.completion = completion
    }

    /// Standbild aufnehmen und Auswahl zeigen. `fallback` läuft, wenn kein Standbild möglich ist.
    static func start(completion: @escaping @MainActor (NSImage?) -> Void, fallback: @escaping @MainActor () -> Void) {
        guard current == nil else { return }
        let candidates = RecordSelection.windowCandidates().map(\.rect)
        Task { @MainActor in
            guard let screens = await FrozenScreenshot.captureScreens() else { fallback(); return }
            let selection = FrozenSelection(screens: screens, candidates: candidates, completion: completion)
            current = selection
            selection.show()
        }
    }

    func show() {
        for screen in screens {
            let w = FrozenWindow(screen: screen, selection: self)
            windows.append(w)
            w.orderFrontRegardless()
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self else { return event }
                return self.key(event.keyCode) ? nil : event
            }
        }
        // Nicht die App aktivieren (macOS ab 14 lehnt das aus dem Hintergrund oft ab), sondern ein Panel, das ohne
        // Aktivierung Tastatur und Zeiger bekommt – sonst bleibt der Zeiger der vorderen App (Pfeil oder unsichtbar)
        mouse = NSEvent.mouseLocation
        let main = windows.first { $0.frame.contains(mouse) } ?? windows.first
        main?.makeKey()
        main?.makeFirstResponder(main?.contentView?.subviews.first)
        NSCursor.crosshair.set()
        // Erst wenn der Fensterserver die Fenster zeigt, bleibt das Fadenkreuz stehen (vorher setzt er den Pfeil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated { if self?.windows.isEmpty == false { NSCursor.crosshair.set() } }
        }
        updateHover()
    }

    /// true = Taste verbraucht
    func key(_ code: UInt16) -> Bool {
        switch code {
        case 53: finish(nil); return true                                        // esc
        case 49: if dragRect == nil { windowMode.toggle(); updateHover() }; return true   // Leertaste
        default: return false
        }
    }

    func updateHover() {
        hoverWindow = windowMode ? candidates.first { $0.contains(mouse) } : nil
    }

    func mouseDown(at p: CGPoint) {
        mouse = p
        if windowMode {
            updateHover()
            if let r = hoverWindow { finish(r) } else { NSSound.beep() }
            return
        }
        dragStart = p
        dragRect = nil
    }

    func mouseDragged(to p: CGPoint) {
        mouse = p
        guard let a = dragStart else { return }
        // Bereich bleibt auf dem Bildschirm, auf dem er begonnen hat
        let screen = screens.first { $0.frame.contains(a) }?.frame ?? .infinite
        let q = CGPoint(x: min(max(p.x, screen.minX), screen.maxX), y: min(max(p.y, screen.minY), screen.maxY))
        dragRect = CGRect(x: min(a.x, q.x), y: min(a.y, q.y), width: abs(a.x - q.x), height: abs(a.y - q.y))
    }

    func mouseUp() {
        defer { dragStart = nil }
        guard let r = dragRect, r.width >= 4, r.height >= 4 else { dragRect = nil; return }
        finish(r)
    }

    func mouseMoved(to p: CGPoint) {
        mouse = p
        if windowMode { updateHover() }
    }

    /// Ergebnis: Ausschnitt aus dem Standbild des Bildschirms, auf dem der Bereich (größtenteils) liegt
    func image(for rect: CGRect) -> NSImage? {
        let screen = screens.max { a, b in
            let ia = a.frame.intersection(rect), ib = b.frame.intersection(rect)
            return ia.width * ia.height < ib.width * ib.height
        }
        return screen?.crop(rect)
    }

    func finish(_ rect: CGRect?) {
        let result = rect.flatMap { image(for: $0) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        Self.current = nil
        completion(result)
    }

    /// Die Auswahl-Ebene neu zeichnen – nicht `contentView`: Das ist die Bild-Ebene, und bei Ebenen zeichnet
    /// `needsDisplay` nur die eigene Ebene neu, nie die der Unteransicht (Rahmen und Schleier blieben sonst stehen)
    private func redraw() { windows.forEach { ($0 as? FrozenWindow)?.overlay.needsDisplay = true } }
}

final class FrozenWindow: NSPanel {
    /// Zeichnet Schleier, Rahmen und Hinweise über dem Standbild
    let overlay: FrozenSelectionView

    init(screen: FrozenScreen, selection: FrozenSelection) {
        overlay = FrozenSelectionView(screen: screen, selection: selection)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isOpaque = true
        backgroundColor = .black
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
        sharingType = .none
        isReleasedWhenClosed = false
        setFrame(screen.frame, display: false)
        // Standbild als feste Ebene; darüber zeichnet nur die Auswahl neu (flüssiges Ziehen auch bei 5K)
        let still = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        still.wantsLayer = true
        still.layer?.contents = screen.image
        still.layer?.contentsGravity = .resize
        overlay.autoresizingMask = [.width, .height]
        still.addSubview(overlay)
        contentView = still
    }
    override var canBecomeKey: Bool { true }
}

final class FrozenSelectionView: NSView {
    private let screen: FrozenScreen
    private weak var selection: FrozenSelection?

    init(screen: FrozenScreen, selection: FrozenSelection) {
        self.screen = screen
        self.selection = selection
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func global(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x + screen.frame.minX, y: p.y + screen.frame.minY)
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        MainActor.assumeIsolated { selection?.mouseMoved(to: global(event)) }
    }
    override func mouseDown(with event: NSEvent) { MainActor.assumeIsolated { selection?.mouseDown(at: global(event)) } }
    override func mouseDragged(with event: NSEvent) { MainActor.assumeIsolated { selection?.mouseDragged(to: global(event)) } }
    override func mouseUp(with event: NSEvent) { MainActor.assumeIsolated { selection?.mouseUp() } }
    override func rightMouseDown(with event: NSEvent) { MainActor.assumeIsolated { selection?.finish(nil) } }
    override func keyDown(with event: NSEvent) {
        let used = MainActor.assumeIsolated { selection?.key(event.keyCode) ?? false }
        if !used { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { drawFrozen() }
    }

    @MainActor private func drawFrozen() {
        guard let selection else { return }
        let origin = screen.frame.origin
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }
        // Leichter Schleier zeigt: eingefroren. Der gewählte Bereich bzw. das Fenster bleibt klar.
        let clear = (selection.dragRect ?? selection.hoverWindow).map(local)
        let veil = NSBezierPath(rect: bounds)
        if let clear { veil.append(NSBezierPath(rect: clear)); veil.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.28).setFill()
        veil.fill()
        if let clear {
            let border = NSBezierPath(rect: clear.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            (selection.windowMode ? NSColor.controlAccentColor : NSColor.white).setStroke()
            border.stroke()
            if selection.windowMode {
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                clear.fill()
            }
            if let r = selection.dragRect { label("\(Int(r.width.rounded())) × \(Int(r.height.rounded()))", near: local(r)) }
        }
        if selection.dragRect == nil {
            hint(selection.windowMode ? "Fenster anklicken · Leertaste: Bereich · esc: abbrechen"
                                      : "Bereich aufziehen · Leertaste: Fenster · esc: abbrechen")
        }
    }

    private func pill(_ text: String, at point: CGPoint, size: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.white]
        let s = (text as NSString).size(withAttributes: attrs)
        let box = CGRect(x: point.x, y: point.y, width: s.width + 16, height: s.height + 8)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 8, y: box.minY + 4), withAttributes: attrs)
    }

    private func label(_ text: String, near r: CGRect) {
        let y = r.minY - 30 >= 4 ? r.minY - 30 : r.maxY + 6
        pill(text, at: CGPoint(x: max(4, r.minX), y: y), size: 12)
    }

    private func hint(_ text: String) {
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width + 16
        pill(text, at: CGPoint(x: bounds.midX - w / 2, y: bounds.maxY - 70), size: 13)
    }
}
