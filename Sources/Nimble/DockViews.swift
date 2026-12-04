import AppKit

// MARK: - Schwebendes Fenster für ein Dock

final class DockPanel: NSPanel {
    var dockID = UUID()
    var isPopup = false
    var suppressMoveCallback = false
    var onMoved: (@MainActor (NSPoint) -> Void)?

    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    convenience init(dockID: UUID) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 120, height: 70),
                  styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered,
                  defer: false)
        self.dockID = dockID
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(windowMoved(_:)),
                                               name: NSWindow.didMoveNotification,
                                               object: self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var topLeft: NSPoint { NSPoint(x: frame.minX, y: frame.maxY) }

    func setTopLeft(_ point: NSPoint) {
        suppressMoveCallback = true
        setFrameTopLeftPoint(point)
        suppressMoveCallback = false
    }

    @objc private func windowMoved(_ note: Notification) {
        guard !suppressMoveCallback, !isPopup else { return }
        onMoved?(topLeft)
    }
}

// MARK: - Wurzelansicht eines Docks: Hintergrund, Inhalt, Drag & Drop, Hover

/// Gemeinsame Schnittstelle für alles, was im Dock einen Eintrag darstellt (Symbol oder Trennstrich)
@MainActor
protocol DockEntryView: NSView {
    var item: DockItem? { get }
}

final class DockContainerView: NSView {
    var dockID = UUID()
    var horizontal = true

    /// Dateien von außen fallen gelassen (URLs, Einfügeposition)
    var onDrop: (@MainActor ([URL], Int) -> Void)?
    /// Eintrag aus einem Dock hierher verschoben (Eintrag, Quell-Dock, Einfügeposition)
    var onMoveItem: (@MainActor (DockItem, UUID, Int) -> Void)?
    /// Maus über dem Dock (true) oder weg (false)
    var onHover: (@MainActor (Bool) -> Void)?
    /// Etwas wird über das Dock gezogen → sofort auffächern
    var onDragEnter: (@MainActor () -> Void)?

    private var backgroundView: NSView?
    private(set) var contentView: NSView?
    private let indicator = NSView()
    private var hoverArea: NSTrackingArea?

    convenience init(empty: Bool) {
        self.init(frame: NSRect(x: 0, y: 0, width: 120, height: 70))
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .URL])
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        indicator.layer?.cornerRadius = 1.5
        indicator.isHidden = true
    }

    override var mouseDownCanMoveWindow: Bool { true }
    override var isOpaque: Bool { false }

    /// Die Symbol-Reihe (bei Docks ohne Einklappen)
    var stack: NSStackView? { contentView as? NSStackView }
    /// Der Fächer (bei einklappbaren und runden Docks)
    var fan: FanView? { contentView as? FanView }

    /// Alle Symbole dieses Docks
    var iconViews: [IconView] {
        if let stack { return stack.arrangedSubviews.compactMap { $0 as? IconView } }
        if let fan { return fan.entries.compactMap { $0 as? IconView } }
        return []
    }

    /// Fächer-Inhalt ohne Auto Layout (Rahmen werden selbst gesetzt und animiert)
    func setManualContent(background: NSView, fan: FanView) {
        backgroundView?.removeFromSuperview()
        contentView?.removeFromSuperview()
        background.autoresizingMask = []
        addSubview(background, positioned: .below, relativeTo: nil)
        backgroundView = background
        fan.frame = bounds
        fan.autoresizingMask = [.width, .height]
        addSubview(fan, positioned: .above, relativeTo: background)
        contentView = fan
        indicator.removeFromSuperview()
        addSubview(indicator, positioned: .above, relativeTo: nil)
        indicator.isHidden = true
    }

    /// Hintergrund austauschen (z. B. eckig → rund), der alte wird ausgeblendet
    func swapBackground(_ new: NSView, animated: Bool, duration: TimeInterval = 0.22) {
        let old = backgroundView
        new.autoresizingMask = []
        addSubview(new, positioned: .below, relativeTo: contentView)
        backgroundView = new
        if animated, let old {
            new.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                new.animator().alphaValue = 1
                old.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated { old.removeFromSuperview() }
            }
        } else {
            old?.removeFromSuperview()
        }
    }

    var currentBackground: NSView? { backgroundView }

    func setContent(background: NSView, content: NSView, padding: CGFloat) {
        backgroundView?.removeFromSuperview()
        contentView?.removeFromSuperview()

        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background, positioned: .below, relativeTo: nil)
        backgroundView = background

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content, positioned: .above, relativeTo: background)
        // Oben links fest, rechts/unten nachgiebig – so gibt es beim Auf-/Zuklappen keine Layout-Konflikte
        let trailing = content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding)
        let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding)
        trailing.priority = .defaultLow
        bottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            content.topAnchor.constraint(equalTo: topAnchor, constant: padding),
            trailing,
            bottom
        ])
        contentView = content

        indicator.removeFromSuperview()
        addSubview(indicator, positioned: .above, relativeTo: nil)
        indicator.isHidden = true
    }

    func applyMenu(_ menu: NSMenu) {
        self.menu = menu
        backgroundView?.menu = menu
        backgroundView?.subviews.forEach { $0.menu = menu }
        contentView?.menu = menu
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    // MARK: Drag & Drop

    /// Dateien aus dem Finder – oder, wenn keine dabei sind, Web-Links (z. B. aus der Adresszeile des Browsers)
    private func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { $0 as? URL }
        if !files.isEmpty { return files }
        return (pb.readObjects(forClasses: [NSURL.self], options: nil) ?? [])
            .compactMap { $0 as? URL }
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    private var entryViews: [NSView] {
        if let stack { return stack.arrangedSubviews.filter { $0 is DockEntryView } }
        if let fan, fan.isLinear { return fan.entries.filter { $0.alphaValue > 0.01 } }
        return []
    }

    /// Einfügen an bestimmter Stelle geht nur bei einer Reihe – rund oder gestapelt wird hinten angefügt
    private var isLinear: Bool { stack != nil || (fan?.isLinear ?? false) }

    /// Position zwischen den Einträgen, an der die Maus gerade ist
    private func insertionIndex(at point: NSPoint) -> Int {
        if let fan, let radial = fan.radialInsertion(at: fan.convert(point, from: self)) {
            return radial.index
        }
        guard isLinear else { return Int.max }
        var index = 0
        for view in entryViews {
            let frame = view.convert(view.bounds, to: self)
            if horizontal {
                if point.x > frame.midX { index += 1 }
            } else {
                if point.y < frame.midY { index += 1 }
            }
        }
        return index
    }

    private func showIndicator(at index: Int, point: NSPoint) {
        if let fan, let radial = fan.radialInsertion(at: fan.convert(point, from: self)) {
            // im Kreis: runder Punkt zwischen den beiden Nachbarn
            let p = convert(radial.marker, from: fan)
            indicator.frame = NSRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
            indicator.layer?.cornerRadius = 5
            indicator.isHidden = false
            return
        }
        indicator.layer?.cornerRadius = 1.5
        guard isLinear else { indicator.isHidden = true; return }
        let views = entryViews
        let thickness: CGFloat = 3
        var rect: NSRect
        if views.isEmpty {
            rect = horizontal
                ? NSRect(x: bounds.midX - 1.5, y: bounds.minY + 8, width: thickness, height: bounds.height - 16)
                : NSRect(x: bounds.minX + 8, y: bounds.midY - 1.5, width: bounds.width - 16, height: thickness)
        } else {
            let frames = views.map { $0.convert($0.bounds, to: self) }
            if horizontal {
                let x: CGFloat
                if index <= 0 { x = frames[0].minX - 3 }
                else if index >= frames.count { x = frames[frames.count - 1].maxX + 1 }
                else { x = (frames[index - 1].maxX + frames[index].minX) / 2 - 1.5 }
                rect = NSRect(x: x, y: frames[0].minY + 4, width: thickness, height: frames[0].height - 8)
            } else {
                let y: CGFloat
                if index <= 0 { y = frames[0].maxY + 1 }
                else if index >= frames.count { y = frames[frames.count - 1].minY - 3 }
                else { y = (frames[index - 1].minY + frames[index].maxY) / 2 - 1.5 }
                rect = NSRect(x: frames[0].minX + 4, y: y, width: frames[0].width - 8, height: thickness)
            }
        }
        indicator.frame = rect
        indicator.isHidden = false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragEnter?()
        onHover?(true)
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Gesperrt: nichts umsortieren; Neues aus dem Finder darf weiter hinein (Ordnersymbole nehmen Dateien selbst an)
        let isInternal = sender.draggingSource is IconView
        if DockStore.shared.config.docksLocked && isInternal {
            indicator.isHidden = true
            return []
        }
        guard isInternal || !fileURLs(from: sender).isEmpty else { return [] }
        let point = convert(sender.draggingLocation, from: nil)
        showIndicator(at: insertionIndex(at: point), point: point)
        return isInternal ? .move : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        indicator.isHidden = true
        onHover?(false)
    }

    /// Ein Ordnersymbol nimmt die Dateien selbst auf – dann keine Einfügemarke zeigen
    func hideDropIndicator() {
        indicator.isHidden = true
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        indicator.isHidden = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        indicator.isHidden = true
        if DockStore.shared.config.docksLocked && sender.draggingSource is IconView { return false }
        let index = insertionIndex(at: convert(sender.draggingLocation, from: nil))
        if let source = sender.draggingSource as? IconView, let item = source.item {
            source.droppedOnDock = true
            onMoveItem?(item, source.dockID, index)
            return true
        }
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls, index)
        return true
    }
}

/// Leitet Drag-&-Drop-Ereignisse an das umgebende Dock weiter.
private extension NSView {
    var enclosingDock: DockContainerView? {
        var v = superview
        while let view = v {
            if let dock = view as? DockContainerView { return dock }
            v = view.superview
        }
        return nil
    }
}

// MARK: - Ein Symbol im Dock (App, Ordner oder Datei) – klickbar und ziehbar

final class IconView: NSView, DockEntryView, NSDraggingSource {
    var item: DockItem?
    var dockID = UUID()
    var onClick: (@MainActor (IconView) -> Void)?
    /// Maus über dem Symbol (für die Hervorhebung im Kreis)
    var onHoverChange: (@MainActor (IconView, Bool) -> Void)?
    /// Wird beim Rausziehen aus allen Docks aufgerufen (Eintrag entfernen)
    var onDraggedOut: (@MainActor (IconView) -> Void)?
    var droppedOnDock = false
    /// Dateien werden gerade über dieses Ordnersymbol gezogen
    private var dropTarget = false { didSet { if dropTarget != oldValue { needsDisplay = true } } }
    /// Zusammengeklappt: Ziehen bewegt das ganze Dock, Klick klappt auf
    var collapsedMode = false
    private var mouseDownEvent: NSEvent?
    private var movingWindow = false

    private var image: NSImage?
    private var iconSize: CGFloat = 48
    private var zoom: CGFloat = 1.15
    private var hovering = false
    private var mouseDownPoint: NSPoint?
    private var dragging = false
    private var hoverArea: NSTrackingArea?
    private var baseToolTip: String?

    nonisolated static let dotSpace: CGFloat = 6

    /// Platz eines Symbols in Leiste und Fächer: Symbol plus Punkt für „läuft“ darunter
    nonisolated static func cellSize(_ size: CGFloat) -> NSSize {
        NSSize(width: size, height: size + dotSpace)
    }

    var isRunning = false { didSet { needsDisplay = true } }

    /// Kurzes Aufflackern beim Klick – Rückmeldung „Klick ist angekommen“, auch bei schnell startenden Apps
    func flashClick() {
        wantsLayer = true
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [1, 0.45, 1]
        flash.keyTimes = [0, 0.35, 1]
        flash.duration = 0.3
        flash.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        layer?.add(flash, forKey: "click")
    }

    /// App startet gerade: Symbol „atmet“ ruhig (Deckkraft), bis sie bereit ist – zeigt, dass der Klick angekommen ist
    var isLaunching = false {
        didSet {
            guard isLaunching != oldValue else { return }
            wantsLayer = true
            guard let layer else { return }
            if isLaunching {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.4
                pulse.duration = 0.75
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(pulse, forKey: "launch")
            } else {
                // Weich zurück auf volle Deckkraft statt zu springen
                let current = layer.presentation()?.opacity ?? 1
                layer.removeAnimation(forKey: "launch")
                let back = CABasicAnimation(keyPath: "opacity")
                back.fromValue = current
                back.toValue = 1
                back.duration = 0.25
                back.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(back, forKey: "launchEnd")
            }
        }
    }

    /// „Symbole anordnen“: leichtes Wackeln um die Mitte, jedes Symbol etwas versetzt
    var isWiggling = false {
        didSet {
            guard isWiggling != oldValue else { return }
            wantsLayer = true
            guard let layer else { return }
            if isWiggling {
                let c = CGPoint(x: bounds.midX, y: bounds.midY)
                func turn(_ deg: CGFloat) -> NSValue {
                    var t = CATransform3DMakeTranslation(c.x, c.y, 0)
                    t = CATransform3DRotate(t, deg * .pi / 180, 0, 0, 1)
                    return NSValue(caTransform3D: CATransform3DTranslate(t, -c.x, -c.y, 0))
                }
                let wiggle = CAKeyframeAnimation(keyPath: "transform")
                wiggle.values = [turn(-2.2), turn(2.2), turn(-2.2)]
                wiggle.duration = 0.28
                wiggle.repeatCount = .infinity
                wiggle.timeOffset = Double.random(in: 0..<0.28)
                layer.add(wiggle, forKey: "wiggle")
            } else {
                layer.removeAnimation(forKey: "wiggle")
            }
        }
    }

    /// Neigung in Grad (für den Stapel) – animierbar
    @objc dynamic var tilt: CGFloat = 0 { didSet { needsDisplay = true } }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == "tilt" { return CABasicAnimation() }
        return super.defaultAnimation(forKey: key)
    }

    /// Kennzeichen aus dem echten Dock (z. B. "3"), nil = keins
    var badge: String? = nil {
        didSet {
            needsDisplay = true
            if let badge, !badge.isEmpty, badge != "•" {
                toolTip = (baseToolTip ?? "") + " – \(badge) neu"
            } else {
                toolTip = baseToolTip
            }
        }
    }

    convenience init(item: DockItem, dockID: UUID, size: CGFloat, zoom: CGFloat) {
        self.init(frame: NSRect(origin: .zero, size: IconView.cellSize(size)))
        self.item = item
        self.dockID = dockID
        self.iconSize = size
        self.zoom = zoom
        image = item.exists
            ? IconView.icon(for: item)
            : NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: nil)
        baseToolTip = item.exists ? item.name : "\(item.name) – nicht gefunden"
        toolTip = baseToolTip
        registerForDraggedTypes([.fileURL, .URL])

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: frame.width),
            heightAnchor.constraint(equalToConstant: frame.height)
        ])
    }

    /// Selbst gesetzte Symbole (z. B. eigene Ordnersymbole) direkt laden –
    /// NSWorkspace setzt sie unter macOS 26 sonst manchmal auf eine helle Platte.
    static func icon(for item: DockItem) -> NSImage {
        if item.isLink { return LinkIcon.image(for: item) }
        if let values = try? item.url.resourceValues(forKeys: [.customIconKey]),
           let custom = values.customIcon,
           let copy = custom.copy() as? NSImage {
            return copy
        }
        return NSWorkspace.shared.icon(forFile: item.path)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        // Größe aus dem aktuellen Rahmen – so wird das Symbol beim Vergrößern (Kreis) mitgezogen
        let side = bounds.width
        let iconRect = NSRect(x: 0, y: 0, width: side, height: side)
        if dropTarget {
            let path = NSBezierPath(roundedRect: iconRect.insetBy(dx: 1, dy: 1), xRadius: side * 0.2, yRadius: side * 0.2)
            NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
            path.stroke()
        } else if hovering {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: iconRect, xRadius: side * 0.2, yRadius: side * 0.2).fill()
        }
        if let image {
            NSGraphicsContext.saveGraphicsState()
            if tilt != 0 {
                // Stapel: leicht gedreht und mit weichem Schatten
                let t = NSAffineTransform()
                t.translateX(by: side / 2, yBy: side / 2)
                t.rotate(byDegrees: tilt)
                t.translateX(by: -side / 2, yBy: -side / 2)
                t.concat()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
                shadow.shadowBlurRadius = 5
                shadow.shadowOffset = NSSize(width: 0, height: -2)
                shadow.set()
            } else {
                NSBezierPath(rect: bounds).addClip()
            }
            let s = side * zoom
            let r = NSRect(x: (side - s) / 2, y: (side - s) / 2, width: s, height: s)
            image.draw(in: r, from: .zero, operation: .sourceOver,
                       fraction: dragging ? 0.35 : 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        if isRunning {
            NSColor.labelColor.withAlphaComponent(0.7).setFill()
            NSBezierPath(ovalIn: NSRect(x: side / 2 - 2, y: side + 1.5, width: 4, height: 4)).fill()
        }
        if badge != nil {
            let d = max(8, min(14, side * 0.22))
            let r = NSRect(x: side - d - 1, y: 1, width: d, height: d)
            NSColor.systemRed.setFill()
            let dot = NSBezierPath(ovalIn: r)
            dot.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
        onHoverChange?(self, true)
        enclosingDock?.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
        onHoverChange?(self, false)
    }

    // MARK: Klicken oder Ziehen

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        movingWindow = false
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        // Zusammengeklappt oder mit gedrückter ⌘-Taste: das ganze Dock verschieben
        // macOS zieht das Fenster selbst. Eigenes Verschieben bricht ab, sobald das Dock beim
        // Speichern der Position neu aufgebaut wird und dieses Symbol nicht mehr im Fenster hängt.
        // Gesperrte Docks: Ziehen an einem Symbol bewegt immer das ganze Dock, nie das Symbol
        let locked = DockStore.shared.config.docksLocked
        if collapsedMode || locked || event.modifierFlags.contains(.command) || movingWindow {
            guard !movingWindow, let start = mouseDownPoint else { return }
            let p = event.locationInWindow
            guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            movingWindow = true
            mouseDownPoint = nil
            window?.performDrag(with: mouseDownEvent ?? event)
            return
        }
        guard !dragging, let start = mouseDownPoint, let item else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 5 else { return }
        dragging = true
        droppedOnDock = false
        needsDisplay = true

        let pasteboardItem: NSPasteboardWriting
        if item.isSeparator {
            pasteboardItem = NSString(string: "Trennstrich")
        } else {
            pasteboardItem = item.url as NSURL
        }
        let dragItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let preview = image ?? NSImage(size: bounds.size)
        dragItem.setDraggingFrame(NSRect(x: 0, y: 0, width: iconSize, height: iconSize), contents: preview)
        _ = beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil; mouseDownEvent = nil }
        if movingWindow {
            movingWindow = false
            return
        }
        guard !dragging, mouseDownPoint != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if bounds.contains(p) { onClick?(self) }
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Nur innerhalb von Nimble verschieben – nicht versehentlich Apps in den Finder kopieren
        context == .withinApplication ? [.move, .copy, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        needsDisplay = true
        // Außerhalb aller Docks losgelassen → wie im echten Dock entfernen
        if !droppedOnDock && operation.isEmpty {
            onDraggedOut?(self)
        }
    }

    // Drag & Drop: Ordnersymbole nehmen Dateien auf (wie im Finder), sonst ans Dock weiterreichen

    /// Dateien, die in diesen Ordner verschoben oder kopiert werden können – nil, wenn das Symbol kein Ziel ist
    private func folderDrop(_ info: NSDraggingInfo) -> (files: [URL], operation: NSDragOperation)? {
        guard let item, item.isFolder, !(info.draggingSource is IconView) else { return nil }
        let folder = item.url.standardizedFileURL
        let files = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { ($0 as? URL)?.standardizedFileURL }
            .filter { src in
                // nicht in sich selbst und nicht dorthin, wo die Datei schon liegt
                src.deletingLastPathComponent().path != folder.path && !folder.path.hasPrefix(src.path + "/") && src.path != folder.path
            }
        guard !files.isEmpty else { return nil }
        let mask = info.draggingSourceOperationMask
        let sameVolume = Self.volume(of: files[0]) != nil && Self.volume(of: files[0]) == Self.volume(of: folder)
        let canCopy = mask.contains(.copy) || mask.contains(.generic)
        // Nur „verschieben“ erlaubt (Ablage auf „Verschieben“) → auch auf ein anderes Laufwerk verschieben
        if mask.contains(.move) && (!canCopy || (sameVolume && mask != .copy)) { return (files, .move) }
        if canCopy { return (files, .copy) }
        return nil
    }

    private static func volume(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let forwarded = enclosingDock?.draggingEntered(sender) ?? []
        if let drop = folderDrop(sender) {
            dropTarget = true
            enclosingDock?.hideDropIndicator()
            return drop.operation
        }
        return forwarded
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let drop = folderDrop(sender) {
            dropTarget = true
            enclosingDock?.hideDropIndicator()
            return drop.operation
        }
        dropTarget = false
        return enclosingDock?.draggingUpdated(sender) ?? []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropTarget = false
        enclosingDock?.draggingExited(sender)
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropTarget = false
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let drop = folderDrop(sender), let folder = item?.url else {
            dropTarget = false
            return enclosingDock?.performDragOperation(sender) ?? false
        }
        dropTarget = false
        enclosingDock?.hideDropIndicator()
        let move = drop.operation == .move
        let files = drop.files
        let sameVolume = Self.volume(of: files[0]) != nil && Self.volume(of: files[0]) == Self.volume(of: folder)
        if move && sameVolume {
            // Verschieben auf demselben Laufwerk geht sofort
            var failed = false
            for src in files {
                do { try FileManager.default.moveItem(at: src, to: ShelfWork.unique(folder.appendingPathComponent(src.lastPathComponent))) }
                catch { failed = true }
            }
            if failed { NSSound.beep() }
        } else {
            // Kopieren (und Verschieben auf ein anderes Laufwerk) kann dauern → im Hintergrund
            Task.detached(priority: .userInitiated) {
                var failed = false
                for src in files {
                    let dest = ShelfWork.unique(folder.appendingPathComponent(src.lastPathComponent))
                    do {
                        if move { try FileManager.default.moveItem(at: src, to: dest) }
                        else { try FileManager.default.copyItem(at: src, to: dest) }
                    } catch { failed = true }
                }
                if failed { await MainActor.run { NSSound.beep() } }
            }
        }
        return true
    }
}

// MARK: - Trennstrich

final class SeparatorView: NSView, DockEntryView {
    var item: DockItem?
    private var horizontalDock = true

    convenience init(item: DockItem, horizontalDock: Bool, length: CGFloat) {
        let size = horizontalDock ? NSSize(width: 9, height: length) : NSSize(width: length, height: 9)
        self.init(frame: NSRect(origin: .zero, size: size))
        self.item = item
        self.horizontalDock = horizontalDock
        registerForDraggedTypes([.fileURL, .URL])
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height)
        ])
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.25).setFill()
        let r: NSRect
        if horizontalDock {
            let h = bounds.height * 0.7
            r = NSRect(x: bounds.midX - 0.5, y: bounds.midY - h / 2, width: 1, height: h)
        } else {
            let w = bounds.width * 0.7
            r = NSRect(x: bounds.midX - w / 2, y: bounds.midY - 0.5, width: w, height: 1)
        }
        NSBezierPath(rect: r).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        enclosingDock?.draggingEntered(sender) ?? []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        enclosingDock?.draggingUpdated(sender) ?? []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        enclosingDock?.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        enclosingDock?.performDragOperation(sender) ?? false
    }
}

// MARK: - Knopf der Klapp- und Kreis-Docks

/// Symbole, die man dem Knopf geben kann (alle aus macOS, nichts wird geladen)
enum DockKnobSymbols {
    static let all: [String] = [
        "briefcase.fill", "hammer.fill", "wrench.and.screwdriver.fill", "chevron.left.forwardslash.chevron.right",
        "terminal.fill", "sparkles", "brain.head.profile", "lightbulb.fill",
        "paintbrush.pointed.fill", "pencil", "photo.fill", "film.fill",
        "music.note", "gamecontroller.fill", "message.fill", "envelope.fill",
        "phone.fill", "person.2.fill", "globe", "safari.fill",
        "cart.fill", "creditcard.fill", "chart.bar.fill", "doc.text.fill",
        "folder.fill", "tray.full.fill", "calendar", "checklist",
        "book.fill", "graduationcap.fill", "house.fill", "heart.fill",
        "star.fill", "bolt.fill", "flame.fill", "leaf.fill",
        "gearshape.fill", "lock.fill", "cloud.fill", "airplane"
    ].filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
}

/// Runder (Klappkreis, Kreis an der Maus) oder eckiger (Klappleiste) Knopf in frei wählbarer Farbe –
/// schlicht als farbige Kuppe oder mit einem gewählten Symbol
final class DockHandleView: NSView {
    var color: NSColor = .systemBlue { didSet { needsDisplay = true } }
    var symbol: String? { didSet { needsDisplay = true } }
    var square = false { didSet { needsDisplay = true } }
    var hasBadge = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let d = min(bounds.width, bounds.height)
        let r = NSRect(x: (bounds.width - d) / 2 + 1, y: (bounds.height - d) / 2 + 1, width: d - 2, height: d - 2)
        let shape: (NSRect) -> NSBezierPath = { [square] r in
            square ? NSBezierPath(roundedRect: r, xRadius: r.width * 0.26, yRadius: r.width * 0.26) : NSBezierPath(ovalIn: r)
        }
        let base = color.usingColorSpace(.sRGB) ?? color
        // Kuppe: oben heller, unten satter (Ansicht ist gespiegelt → Winkel 90 läuft von oben nach unten)
        NSGradient(colors: [base.blended(withFraction: 0.30, of: .white) ?? base,
                            base,
                            base.blended(withFraction: 0.22, of: .black) ?? base],
                   atLocations: [0, 0.5, 1], colorSpace: .sRGB)?
            .draw(in: shape(r), angle: 90)
        // leichter Glanz oben
        NSGraphicsContext.saveGraphicsState()
        let shineRect = r.insetBy(dx: d * 0.06, dy: d * 0.06)
        shape(shineRect).addClip()
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.35), NSColor.white.withAlphaComponent(0)],
                   atLocations: [0, 0.5], colorSpace: .sRGB)?
            .draw(in: shineRect, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        // feiner dunkler Rand
        NSColor.black.withAlphaComponent(0.18).setStroke()
        let rim = shape(r.insetBy(dx: 0.5, dy: 0.5))
        rim.lineWidth = max(0.5, d * 0.03)
        rim.stroke()

        if let name = symbol, let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: d * 0.40, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            let sym = img.withSymbolConfiguration(cfg) ?? img
            let s = sym.size
            let target = NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.shadowBlurRadius = 1
            shadow.set()
            sym.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        if hasBadge {
            let b = max(7, d * 0.26)
            NSColor.systemRed.setFill()
            let dot = NSBezierPath(ovalIn: NSRect(x: r.maxX - b, y: r.minY, width: b, height: b))
            dot.fill()
            NSColor.white.setStroke()
            dot.lineWidth = 1.2
            dot.stroke()
        }
    }
}

// MARK: - Farben als Hex speichern

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }

    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#FFFFFF" }
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
