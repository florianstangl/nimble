import AppKit
import PDFKit
import QuickLookThumbnailing

// MARK: - Schütteln erkennen

/// Erkennt ein kurzes Hin-und-her der Maus: mehrere Richtungswechsel mit genug Ausschlag in kurzer Zeit.
/// Langsames Hin- und Herziehen oder Zittern zählt nicht.
struct ShakeDetector {
    static let minSwing: CGFloat = 30        // so weit muss die Maus je Ausschlag laufen (Punkte)
    static let window: TimeInterval = 0.7    // in dieser Zeit …
    static let neededTurns = 3               // … so viele Richtungswechsel

    private var extreme: CGFloat?
    private var direction: CGFloat = 0
    private var turns: [TimeInterval] = []

    mutating func reset() {
        extreme = nil
        direction = 0
        turns = []
    }

    /// true, sobald ein Schütteln erkannt ist (danach beginnt die Zählung neu)
    mutating func add(x: CGFloat, at t: TimeInterval) -> Bool {
        guard let e = extreme else { extreme = x; return false }
        let delta = x - e
        if direction == 0 {
            if abs(delta) >= Self.minSwing {
                direction = delta > 0 ? 1 : -1
                extreme = x
            }
            return false
        }
        if delta * direction > 0 { extreme = x; return false }    // weiter in dieselbe Richtung
        guard abs(delta) >= Self.minSwing else { return false }   // kleines Zittern
        direction = -direction
        extreme = x
        turns.append(t)
        turns.removeAll { t - $0 > Self.window }
        guard turns.count >= Self.neededTurns else { return false }
        turns.removeAll()
        return true
    }
}

// MARK: - Ablage

/// Ablage für Dateien: Wer Dateien zieht und dabei die Maus schüttelt, bekommt eine kleine Ablage
/// (unter dem Menüleistensymbol oder an der Maus). Dort parken die Dateien, bis man sie woanders hinzieht.
/// Die Ablage merkt sich nur, wo die Dateien liegen – kopiert wird nichts. Ob das Ziel verschiebt oder
/// kopiert, entscheidet wie immer der Finder (gleiches Laufwerk: verschieben, ⌥: kopieren).
@MainActor
final class FileShelf: NSObject, NSDraggingSource {
    static let width: CGFloat = 240

    private let store: DockStore
    /// Rahmen des Dost-Symbols in der Menüleiste (Bildschirmkoordinaten)
    var menuBarAnchor: (@MainActor () -> NSRect?)?

    private var monitor: Any?
    private(set) var panel: NSPanel?
    private var dropView: ShelfDropView?
    private var stack: NSStackView?
    private(set) var urls: [URL] = []
    private var shownByShake = false
    private var shake = ShakeDetector()
    private var dragBaseline = 0          // changeCount der Zieh-Zwischenablage beim letzten Loslassen
    private var checkedCount = -1
    private var checkedHasFiles = false
    private var outgoing: [URL] = []
    /// Läuft gerade ein Arbeitsschritt (packen, umwandeln …)? Text steht dann in der Kopfzeile.
    private(set) var busy: String?
    private var notice: String?
    private var noticeTask: Task<Void, Never>?
    private var previewWindow: ShelfPreviewWindow?
    private var cleanedWorkFolder = false

    private var cfg: ShelfConfig { store.config.clipboard.shelf }

    init(store: DockStore) {
        self.store = store
        super.init()
    }

    // MARK: Ein/aus

    func sync() {
        if !cleanedWorkFolder {
            // Ergebnisse der letzten Sitzung (ZIPs, umgewandelte Bilder) wegräumen – die Ablage startet leer
            cleanedWorkFolder = true
            ShelfWork.clearWorkFolder()
        }
        let moduleOn = store.config.modules.clipboard
        let watch = moduleOn && cfg.shake
        if watch, monitor == nil {
            dragBaseline = NSPasteboard(name: .drag).changeCount
            // Mausereignisse anderer Apps mitlesen – braucht keine Berechtigung
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                let up = event.type == .leftMouseUp
                MainActor.assumeIsolated { self?.mouse(up: up) }
            }
        } else if !watch, let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        if !moduleOn { hide(clear: true) }
    }

    private func mouse(up: Bool) {
        let pb = NSPasteboard(name: .drag)
        if up {
            dragBaseline = pb.changeCount
            shake.reset()
            // Geschüttelt, aber nichts abgelegt → wieder weg
            if shownByShake && urls.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.shownByShake, self.urls.isEmpty else { return }
                        self.hide(clear: false)
                    }
                }
            }
            return
        }
        guard panel?.isVisible != true else { return }
        let count = pb.changeCount
        guard count != dragBaseline else { return }          // gerade wird nichts Neues gezogen
        if count != checkedCount {
            checkedCount = count
            checkedHasFiles = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }
        guard checkedHasFiles else { return }
        if shake.add(x: NSEvent.mouseLocation.x, at: ProcessInfo.processInfo.systemUptime) {
            show(byShake: true)
        }
    }

    // MARK: Zeigen und schließen

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible { hide(clear: cfg.clearOnClose) } else { show(byShake: false) }
    }

    func show(byShake: Bool) {
        if panel == nil { makePanel() }
        guard let panel else { return }
        if !panel.isVisible {
            shownByShake = byShake
            rebuild()
            place(panel)
        } else if !byShake {
            shownByShake = false
        }
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel) {
        let size = panel.frame.size
        var origin: NSPoint
        if cfg.position == .menuBar, let anchor = menuBarAnchor?(), anchor.width > 0 {
            origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - 6 - size.height)
        } else {
            let m = NSEvent.mouseLocation
            origin = NSPoint(x: m.x - size.width / 2, y: m.y - size.height / 2)
        }
        let probe = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height)
        if let vf = (NSScreen.screens.first { NSMouseInRect(probe, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
            origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 6)
        }
        panel.setFrameOrigin(origin)
    }

    func hide(clear: Bool) {
        if clear { urls = [] }
        shownByShake = false
        panel?.orderOut(nil)
    }

    // MARK: Inhalt

    func add(_ new: [URL]) {
        let known = Set(urls.map { $0.standardizedFileURL.path })
        urls += new.filter { !known.contains($0.standardizedFileURL.path) }
        shownByShake = false
        rebuild()
    }

    func remove(_ gone: [URL]) {
        let paths = Set(gone.map { $0.standardizedFileURL.path })
        urls.removeAll { paths.contains($0.standardizedFileURL.path) }
        if urls.isEmpty { hide(clear: true) } else { rebuild() }
    }

    // MARK: Herausziehen

    private func beginDrag(_ list: [URL], from view: NSView, event: NSEvent) {
        guard !list.isEmpty else { return }
        outgoing = list
        let p = view.convert(event.locationInWindow, from: nil)
        let items: [NSDraggingItem] = list.enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let off = CGFloat(min(i, 4)) * 4
            item.setDraggingFrame(NSRect(x: p.x - 24 + off, y: p.y - 24 - off, width: 48, height: 48), contents: icon)
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Auch innerhalb von Dost (Ordnersymbole in Docks); die Ablage selbst lehnt eigene Dateien ab
        [.copy, .move, .generic, .link]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Eigene Ziehvorgänge sieht der globale Monitor nicht – Stand hier nachziehen
        dragBaseline = NSPasteboard(name: .drag).changeCount
        shake.reset()
        let done = outgoing
        outgoing = []
        guard operation != [] else { return }
        // Verschoben: die Datei liegt nicht mehr am alten Ort → in jedem Fall raus
        let moved = done.filter { !FileManager.default.fileExists(atPath: $0.path) }
        if cfg.removeAfterDrop { remove(done) } else if !moved.isEmpty { remove(moved) }
        if cfg.closeAfterDrop { hide(clear: cfg.clearOnClose) }
    }

    fileprivate func received(_ new: [URL]) {
        dragBaseline = NSPasteboard(name: .drag).changeCount
        shake.reset()
        add(new)
    }

    // MARK: Fenster

    private func makePanel() {
        let panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 140),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let drop = ShelfDropView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 140))
        drop.autoresizingMask = [.width, .height]
        drop.onDrop = { [weak self] urls in self?.received(urls) }
        drop.isOwnDrag = { [weak self] info in (info.draggingSource as AnyObject?) === self }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: drop.topAnchor),
            stack.leadingAnchor.constraint(equalTo: drop.leadingAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        panel.contentView = drop
        self.panel = panel
        self.dropView = drop
        self.stack = stack
    }

    fileprivate func rebuild() {
        guard let panel, let stack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let inner = Self.width - 20

        // Kopfzeile: Titel, Aktionen, Schließen
        let titleText: String
        if let busy {
            titleText = busy
        } else if let notice {
            titleText = notice
        } else {
            titleText = urls.isEmpty ? "Ablage" : (urls.count == 1 ? "Ablage · 1 Datei" : "Ablage · \(urls.count) Dateien")
        }
        let title = Self.label(titleText, size: 11, weight: .semibold,
                               color: busy != nil ? .controlAccentColor : (notice != nil ? .systemOrange : .secondaryLabelColor))
        title.toolTip = notice
        let close = ShelfButton(symbol: "xmark.circle.fill",
                                help: cfg.clearOnClose ? "Ablage leeren und schließen" : "Ablage schließen (Inhalt bleibt)") { [weak self] in
            guard let self else { return }
            self.hide(clear: self.cfg.clearOnClose)
        }
        var headerViews: [NSView] = [title, NSView()]
        if !urls.isEmpty {
            let more = ShelfButton(symbol: "ellipsis.circle", help: "Aktionen für alle Dateien") { }
            more.onPress = { [weak self, weak more] in
                guard let self, let more else { return }
                self.actionsMenu(for: self.urls).popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 4), in: more)
            }
            headerViews.append(more)
        }
        headerViews.append(close)
        let header = NSStackView(views: headerViews)
        header.orientation = .horizontal
        header.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(header)

        if urls.isEmpty {
            let hint = ShelfHintView(text: "Dateien hier ablegen")
            hint.widthAnchor.constraint(equalToConstant: inner).isActive = true
            hint.heightAnchor.constraint(equalToConstant: 76).isActive = true
            stack.addArrangedSubview(hint)
        } else {
            let pile = ShelfPileView(urls: urls, width: inner) { [weak self] in
                guard let self else { return }
                self.remove(self.urls)
            }
            pile.onDrag = { [weak self, weak pile] event in
                guard let self, let pile else { return }
                self.beginDrag(self.urls, from: pile, event: event)
            }
            pile.onMenu = { [weak self] in
                guard let self else { return nil }
                return self.actionsMenu(for: self.urls)
            }
            stack.addArrangedSubview(pile)
            if urls.count > 1 {
                for url in urls.prefix(8) {
                    let row = ShelfRowView(url: url, width: inner) { [weak self] in self?.remove([url]) }
                    row.onDrag = { [weak self, weak row] event in
                        guard let self, let row else { return }
                        self.beginDrag([url], from: row, event: event)
                    }
                    row.onMenu = { [weak self] in self?.actionsMenu(for: [url]) }
                    stack.addArrangedSubview(row)
                }
                if urls.count > 8 {
                    stack.addArrangedSubview(Self.label("+ \(urls.count - 8) weitere", size: 11, weight: .regular,
                                                        color: .tertiaryLabelColor))
                }
            }
        }
        stack.layoutSubtreeIfNeeded()
        let h = ceil(stack.fittingSize.height)
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - h, width: Self.width, height: h), display: true)
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - Bausteine

private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Eigenes Vorschaufenster: Bilder und PDFs zeichnet Dost selbst, alles andere zeigt ein großes
/// Vorschaubild von macOS (Quick Look). Braucht nicht, dass Dost die aktive App ist.
final class ShelfPreviewWindow: NSPanel {
    private var items: [URL] = []
    private var index = 0
    private let stage = NSView()
    private let counter = NSTextField(labelWithString: "")
    private var navigation: [NSView] = []
    private var request: QLThumbnailGenerator.Request?

    init(items: [URL]) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        minSize = NSSize(width: 320, height: 240)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
        root.material = .windowBackground
        root.state = .active
        stage.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stage)

        let prev = ShelfButton(symbol: "chevron.left", help: "Vorherige Datei (←)") { [weak self] in self?.step(-1) }
        let next = ShelfButton(symbol: "chevron.right", help: "Nächste Datei (→)") { [weak self] in self?.step(1) }
        counter.font = .systemFont(ofSize: 11, weight: .medium)
        counter.textColor = .secondaryLabelColor
        navigation = [prev, counter, next]
        let open = NSButton(title: "Öffnen", target: self, action: #selector(openCurrent))
        open.controlSize = .small
        open.bezelStyle = .rounded
        let bar = NSStackView(views: [prev, counter, next, open])
        bar.orientation = .horizontal
        bar.spacing = 10
        bar.setCustomSpacing(18, after: next)
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: root.topAnchor, constant: 32),
            stage.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stage.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stage.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
            bar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        contentView = root
        show(items)
    }

    func show(_ items: [URL]) {
        self.items = items
        index = 0
        showCurrent()
    }

    private func step(_ delta: Int) {
        guard !items.isEmpty else { return }
        index = (index + delta + items.count) % items.count
        showCurrent()
    }

    @objc private func openCurrent() {
        guard items.indices.contains(index) else { return }
        NSWorkspace.shared.open(items[index])
    }

    private func place(_ view: NSView) {
        stage.subviews.forEach { $0.removeFromSuperview() }
        view.frame = stage.bounds
        view.autoresizingMask = [.width, .height]
        stage.addSubview(view)
    }

    private func imageView(_ image: NSImage?) -> NSImageView {
        let iv = NSImageView()
        iv.image = image
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.imageAlignment = .alignCenter
        return iv
    }

    private func showCurrent() {
        guard items.indices.contains(index) else { return }
        let url = items[index]
        title = FileManager.default.displayName(atPath: url.path)
        counter.stringValue = "\(index + 1) von \(items.count)"
        navigation.forEach { $0.isHidden = items.count < 2 }
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = nil
        layoutIfNeeded()

        if ShelfWork.isPDF(url), let doc = PDFDocument(url: url) {
            let pdf = PDFView()
            pdf.document = doc
            pdf.autoScales = true
            pdf.displayMode = .singlePageContinuous
            pdf.backgroundColor = .clear
            place(pdf)
        } else if ShelfWork.isImage(url), let image = Self.orientedImage(url) {
            place(imageView(image))
        } else {
            // Erst das Symbol, dann – sobald fertig – das Vorschaubild von macOS
            let iv = imageView(NSWorkspace.shared.icon(forFile: url.path))
            place(iv)
            let side = max(stage.bounds.width, stage.bounds.height, 256)
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: backingScaleFactor, representationTypes: .thumbnail)
            request = req
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak iv] rep, _ in
                guard let cg = rep?.cgImage else { return }
                let size = NSSize(width: cg.width, height: cg.height)
                Task { @MainActor in iv?.image = NSImage(cgImage: cg, size: size) }
            }
        }
    }

    /// Bild richtig herum (EXIF-Ausrichtung), höchstens 3000 px
    static func orientedImage(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3000,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // Pfeiltasten, Leertaste und esc, sobald das Fenster aktiv ist
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 49, 53: close()
        default: super.keyDown(with: event)
        }
    }

    override func close() {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = nil
        super.close()
    }
}

/// Hintergrund der Ablage, nimmt Dateien an
final class ShelfDropView: NSVisualEffectView {
    var onDrop: (@MainActor ([URL]) -> Void)?
    var isOwnDrag: (@MainActor (NSDraggingInfo) -> Bool)?
    private var highlighted = false { didSet { updateBorder() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = FileShelf.roundedMask(radius: 14)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        let border = CALayer()
        border.name = "border"
        layer?.addSublayer(border)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateBorder()
    }

    private func updateBorder() {
        guard let border = layer?.sublayers?.first(where: { $0.name == "border" }) else { return }
        border.frame = bounds.insetBy(dx: 1, dy: 1)
        border.cornerRadius = 13
        border.borderWidth = highlighted ? 2 : 0
        border.borderColor = NSColor.controlAccentColor.cgColor
    }

    private func accepts(_ info: NSDraggingInfo) -> Bool {
        if isOwnDrag?(info) == true { return false }
        return info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard accepts(sender) else { return [] }
        highlighted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts(sender) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

/// Fläche, aus der man Dateien herauszieht
class ShelfDragView: NSView {
    var onDrag: (@MainActor (NSEvent) -> Void)?
    var onMenu: (@MainActor () -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
    private var downPoint: NSPoint?

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { downPoint = nil }
    override func mouseDragged(with event: NSEvent) {
        guard let a = downPoint else { return }
        let b = event.locationInWindow
        guard hypot(b.x - a.x, b.y - a.y) > 3 else { return }
        downPoint = nil
        onDrag?(event)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

/// Stapel mit bis zu drei Symbolen – zieht alle Dateien auf einmal
final class ShelfPileView: ShelfDragView {
    init(urls: [URL], width: CGFloat, onRemove: @escaping @MainActor () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 60).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor

        let shown = Array(urls.prefix(3))
        for (i, url) in shown.enumerated().reversed() {
            let iv = NSImageView(frame: NSRect(x: 8 + CGFloat(i) * 10, y: 8 - CGFloat(i) * 1.5, width: 44, height: 44))
            iv.image = NSWorkspace.shared.icon(forFile: url.path)
            iv.imageScaling = .scaleProportionallyUpOrDown
            addSubview(iv)
        }
        let textX = 8 + CGFloat(shown.count - 1) * 10 + 52
        let name = urls.count == 1 ? FileManager.default.displayName(atPath: urls[0].path) : "Alle \(urls.count) Dateien"
        let title = FileShelf.label(name, size: 12.5, weight: .medium, color: .labelColor)
        title.frame = NSRect(x: textX, y: 31, width: width - textX - 30, height: 17)
        addSubview(title)
        let sub = FileShelf.label("Zum Ziel ziehen", size: 11, weight: .regular, color: .secondaryLabelColor)
        sub.frame = NSRect(x: textX, y: 13, width: width - textX - 30, height: 15)
        addSubview(sub)
        // Entfernen: bei einer Datei genau diese, sonst alle (die Dateien selbst bleiben, wo sie sind)
        let help = urls.count == 1 ? "Aus der Ablage nehmen (Datei bleibt, wo sie ist)"
                                   : "Alle aus der Ablage nehmen (Dateien bleiben, wo sie sind)"
        let remove = ShelfButton(symbol: "xmark", help: help, action: onRemove)
        remove.frame = NSRect(x: width - 24, y: 22, width: 16, height: 16)
        addSubview(remove)
        toolTip = urls.map(\.path).joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Eine Datei: Symbol, Name, Entfernen
final class ShelfRowView: ShelfDragView {
    init(url: URL, width: CGFloat, onRemove: @escaping @MainActor () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 22))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        let iv = NSImageView(frame: NSRect(x: 4, y: 3, width: 16, height: 16))
        iv.image = NSWorkspace.shared.icon(forFile: url.path)
        addSubview(iv)
        let name = FileShelf.label(FileManager.default.displayName(atPath: url.path), size: 12, weight: .regular, color: .labelColor)
        name.frame = NSRect(x: 26, y: 3, width: width - 26 - 24, height: 16)
        addSubview(name)
        let remove = ShelfButton(symbol: "xmark", help: "Aus der Ablage nehmen (Datei bleibt, wo sie ist)", action: onRemove)
        remove.frame = NSRect(x: width - 20, y: 3, width: 16, height: 16)
        addSubview(remove)
        toolTip = url.path
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Gestrichelte Fläche, solange die Ablage leer ist
final class ShelfHintView: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = FileShelf.label(text, size: 12, weight: .medium, color: .secondaryLabelColor)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        path.setLineDash([5, 4], count: 2, phase: 0)
        path.lineWidth = 1.5
        NSColor.tertiaryLabelColor.setStroke()
        path.stroke()
    }
}

final class ShelfButton: NSButton {
    private var handler: (@MainActor () -> Void)?
    var onPress: (@MainActor () -> Void)? {
        get { handler }
        set { handler = newValue; target = self; action = #selector(fire) }
    }

    convenience init(symbol: String, help: String, action: @escaping @MainActor () -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .tertiaryLabelColor
        toolTip = help
        handler = action
        target = self
        self.action = #selector(fire)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    @objc private func fire() { handler?() }
}

// MARK: - Teilen

/// Untermenü „Teilen“ mit den Diensten von macOS (AirDrop, Mail, Nachrichten …).
/// Der Standard-Menüpunkt von `NSSharingServicePicker` bleibt in Menüs aus schwebenden Fenstern leer –
/// darum die Dienste selbst auflisten.
@MainActor
enum ShareMenu {
    static func item(for items: [URL]) -> NSMenuItem {
        let parent = NSMenuItem(title: "Teilen", action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        let sub = NSMenu()
        sub.autoenablesItems = false
        for service in services(for: items) {
            let entry = ShelfMenuItem(service.title) {
                NSApp.activate(ignoringOtherApps: true)
                service.perform(withItems: items)
            }
            entry.image = service.image
            sub.addItem(entry)
        }
        if sub.items.isEmpty { sub.addItem(ShelfMenuItem("Kein Dienst verfügbar", enabled: false) {}) }
        parent.submenu = sub
        return parent
    }

    /// Als Menü direkt unter einem Knopf zeigen
    static func popUp(for items: [URL], below view: NSView) {
        guard let sub = item(for: items).submenu else { return }
        sub.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // Die Liste der Dienste gibt es nur noch über diese (als veraltet markierte, aber funktionierende) Abfrage.
    private static func services(for items: [URL]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: items)
    }
}

// MARK: - Aktionen (Rechtsklick und „⋯“)

/// Menüpunkt mit eigener Aktion
final class ShelfMenuItem: NSMenuItem {
    private var handler: (@MainActor () -> Void)?

    convenience init(_ title: String, symbol: String? = nil, enabled: Bool = true, action: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        handler = action
        target = self
        isEnabled = enabled
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @objc private func fire() { MainActor.assumeIsolated { handler?() } }
}

extension FileShelf {
    func actionsMenu(for targets: [URL]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard busy == nil else {
            menu.addItem(ShelfMenuItem("Bitte warten …", enabled: false) {})
            return menu
        }
        let many = targets.count > 1

        // Ansehen und weitergeben
        menu.addItem(ShelfMenuItem("Schnellansicht", symbol: "eye") { [weak self] in self?.quickLook(targets) })
        menu.addItem(ShareMenu.item(for: targets))
        menu.addItem(ShelfMenuItem("Im Finder zeigen", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(targets)
        })
        menu.addItem(ShelfMenuItem(many ? "Pfade kopieren" : "Pfad kopieren", symbol: "doc.on.doc") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(targets.map(\.path).joined(separator: "\n"), forType: .string)
        })
        menu.addItem(.separator())

        // Packen
        if targets.allSatisfy(ShelfWork.isZip) {
            menu.addItem(ShelfMenuItem("Entpacken", symbol: "arrow.up.bin") { [weak self] in
                self?.runJob("wird entpackt …", sources: targets) { try ShelfWork.unzip(targets) }
            })
        } else {
            menu.addItem(ShelfMenuItem(many ? "Als ZIP packen (\(targets.count))" : "Als ZIP packen", symbol: "archivebox") { [weak self] in
                self?.runJob("wird gepackt …", sources: targets) { try ShelfWork.zip(targets) }
            })
        }

        // Bilder
        let images = targets.filter(ShelfWork.isImage)
        if !images.isEmpty {
            let sub = NSMenu()
            sub.autoenablesItems = false
            func convert(_ title: String, _ format: ShelfWork.ImageFormat, maxPixel: Int? = nil, strip: Bool = false) {
                sub.addItem(ShelfMenuItem(title) { [weak self] in
                    self?.runJob("Bilder werden umgewandelt …", sources: images) {
                        try ShelfWork.convertImages(images, format: format, maxPixel: maxPixel, stripMetadata: strip)
                    }
                })
            }
            convert("Als JPEG", .jpeg)
            convert("Als PNG", .png)
            if ShelfWork.canWriteHEIC { convert("Als HEIC", .heic) }
            sub.addItem(.separator())
            for px in [1280, 1920, 2560] { convert("Verkleinern auf \(px) px", .same, maxPixel: px) }
            sub.addItem(.separator())
            convert("Ortsdaten und Kamera-Infos entfernen", .same, strip: true)
            let parent = NSMenuItem(title: images.count > 1 ? "Bilder umwandeln (\(images.count))" : "Bild umwandeln",
                                    action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            parent.submenu = sub
            menu.addItem(parent)
            if images.count == 1, let image = images.first {
                menu.addItem(ShelfMenuItem("Bild bearbeiten …", symbol: "pencil.tip.crop.circle") { [weak self] in self?.edit(image) })
            }
            menu.addItem(ShelfMenuItem("Text erkennen und kopieren", symbol: "text.viewfinder") { [weak self] in
                self?.recognizeText(in: images)
            })
        }

        // PDF
        let pdfParts = targets.filter { ShelfWork.isImage($0) || ShelfWork.isPDF($0) }
        if !pdfParts.isEmpty && (pdfParts.count > 1 || !images.isEmpty) {
            let title = pdfParts.count > 1 ? "Als PDF zusammenfügen (\(pdfParts.count))" : "Als PDF"
            menu.addItem(ShelfMenuItem(title, symbol: "doc.richtext") { [weak self] in
                self?.runJob("PDF wird erstellt …", sources: pdfParts) { try ShelfWork.makePDF(pdfParts) }
            })
        }

        menu.addItem(.separator())
        menu.addItem(ShelfMenuItem(many ? "Alle aus der Ablage nehmen" : "Aus der Ablage nehmen", symbol: "xmark") { [weak self] in
            self?.remove(targets)
        })
        menu.addItem(.separator())
        menu.addItem(Guide.menuItem("ablage"))
        return menu
    }

    /// Bild im Bearbeitungsfenster öffnen; „OK“ ersetzt es in der Ablage durch die bearbeitete Fassung
    private func edit(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { NSSound.beep(); return }
        ImageEditorWindow.open(image: image, title: url.lastPathComponent) { [weak self] rep in
            guard let self, let png = rep.representation(using: .png, properties: [:]),
                  let job = try? ShelfWork.jobFolder() else { return }
            let out = job.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".png")
            guard (try? png.write(to: out, options: .atomic)) != nil else { NSSound.beep(); return }
            self.replace([url], with: [out])
        }
    }

    private func recognizeText(in images: [URL]) {
        busy = "Text wird erkannt …"
        rebuild()
        Task { [weak self] in
            var parts: [String] = []
            for url in images {
                let text = await TextRecognizer.recognize(fileAt: url)
                if !text.isEmpty { parts.append(text) }
            }
            guard let self else { return }
            self.busy = nil
            if parts.isEmpty {
                NSSound.beep()
                self.showNotice("Kein Text gefunden")
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(parts.joined(separator: "\n\n"), forType: .string)
                self.showNotice("Text kopiert")
            }
        }
    }

    /// Arbeitsschritt im Hintergrund; das Ergebnis ersetzt die bearbeiteten Dateien an ihrer Stelle in der Ablage
    func runJob(_ title: String, sources: [URL], work: @escaping @Sendable () throws -> [URL]) {
        guard busy == nil else { return }
        busy = title
        rebuild()
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[URL], Error> in
                Result { try work() }
            }.value
            guard let self else { return }
            self.busy = nil
            switch result {
            case .success(let made):
                self.replace(sources, with: made)
            case .failure(let error):
                NSSound.beep()
                self.showNotice(error.localizedDescription)
            }
        }
    }

    private func replace(_ sources: [URL], with results: [URL]) {
        let gone = Set(sources.map { $0.standardizedFileURL.path })
        let first = urls.firstIndex { gone.contains($0.standardizedFileURL.path) } ?? urls.count
        let before = urls[..<first].count
        var rest = urls.filter { !gone.contains($0.standardizedFileURL.path) }
        let known = Set(rest.map { $0.standardizedFileURL.path })
        rest.insert(contentsOf: results.filter { !known.contains($0.standardizedFileURL.path) }, at: min(before, rest.count))
        urls = rest
        if urls.isEmpty { hide(clear: true) } else { rebuild() }
    }

    private func showNotice(_ text: String) {
        notice = text
        rebuild()
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.notice = nil
            self.rebuild()
        }
    }

    // MARK: Schnellansicht

    func quickLook(_ targets: [URL]) {
        guard !targets.isEmpty else { return }
        previewWindow?.close()
        let window = ShelfPreviewWindow(items: targets)
        // Neben der Ablage, sonst mittig auf dem Bildschirm der Maus
        let screen = panel?.screen ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2))
        }
        window.orderFrontRegardless()
        window.makeKey()
        previewWindow = window
    }
}
