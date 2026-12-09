import AppKit
import AVFoundation
import Combine
import ScreenCaptureKit
import SwiftUI

// MARK: - Farben

enum RecorderColors {
    static func frame(_ c: RecorderConfig.FrameColor) -> NSColor {
        switch c {
        case .neon: return NSColor(srgbRed: 0.22, green: 1.0, blue: 0.08, alpha: 1)
        case .gold: return NSColor(srgbRed: 1.0, green: 0.78, blue: 0.24, alpha: 1)
        }
    }
    static let paused = NSColor.systemOrange
}

/// Mikrofone, die macOS kennt (für Auswahl und Anzeige)
enum Microphones {
    struct Device: Identifiable, Hashable { let id: String; let name: String }

    static var all: [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func name(for id: String?) -> String {
        if let id, let d = AVCaptureDevice(uniqueID: id) { return d.localizedName }
        return AVCaptureDevice.default(for: .audio)?.localizedName ?? "Mikrofon"
    }
}

// MARK: - Auswahl: Bereich, Fenster oder Bildschirm

/// Was aufgenommen werden soll (Bildschirmkoordinaten unten links)
struct RecordChoice {
    var mode: RecorderConfig.Mode
    var rect: CGRect
    var windowID: CGWindowID?
    var displayID: CGDirectDisplayID
    /// iPhone: geöffnete Quelle mit Vorschau – geht mit der Wahl an die Aufnahme über
    var phone: PhonePreview? = nil
}

@MainActor
final class SelectionModel: ObservableObject {
    @Published var mode: RecorderConfig.Mode
    @Published var hasChoice = false
    @Published var microphone: Bool
    @Published var systemAudio: Bool
    @Published var microphoneID: String?
    /// Mikrofon ist in den Systemeinstellungen nicht freigegeben
    @Published var micDenied = false
    let devices = Microphones.all
    /// Mithören vor der Aufnahme: zeigt, ob das gewählte Mikrofon Ton liefert
    let preview = AudioLevels()
    /// Angeschlossene iPhones/iPads und das gewählte
    @Published var phones: [Phones.Device] = []
    @Published var phoneID: String?
    @Published var phoneProblem: String?

    init(cfg: RecorderConfig) {
        mode = cfg.mode
        microphone = cfg.microphone
        systemAudio = cfg.systemAudio
        // Gemerktes Mikrofon ist nicht angeschlossen → Standard
        microphoneID = devices.contains { $0.id == cfg.microphoneID } ? cfg.microphoneID : nil
    }

    /// Ein Wert für die Mikrofon-Auswahl: "off", "default" oder die Kennung des Geräts
    var micChoice: String {
        get { microphone ? (microphoneID ?? "default") : "off" }
        set {
            microphone = newValue != "off"
            microphoneID = (newValue == "off" || newValue == "default") ? nil : newValue
        }
    }

    var micLabel: String {
        guard microphone else { return "Ohne Mikrofon" }
        return Microphones.name(for: microphoneID)
    }

    var hint: String {
        switch mode {
        case .area: return hasChoice ? "Innen ziehen = verschieben · an Ecken und Kanten = Größe ändern · ↩ aufnehmen" : "Bereich mit der Maus aufziehen"
        case .window: return hasChoice ? "↩ aufnehmen · anderes Fenster anklicken" : "Fenster anklicken"
        case .screen: return hasChoice ? "↩ aufnehmen" : "Bildschirm anklicken"
        case .audio: return canRecordAudio ? "Nur Ton, ohne Bild – klein und sofort fertig · ↩ aufnehmen"
                                           : "Für eine Tonaufnahme Mikrofon oder Systemton einschalten"
        case .iphone:
            if let phoneProblem { return phoneProblem }
            if phones.isEmpty { return "iPhone per Kabel anschließen und entsperren – beim ersten Mal „Vertrauen“ tippen" }
            return hasChoice ? "Bildschirm von „\(phoneName)“ · ↩ aufnehmen" : "„\(phoneName)“ wird geöffnet …"
        }
    }

    var phoneName: String { phones.first { $0.id == phoneID }?.name ?? "iPhone" }

    /// Nur Ton: mindestens eine Tonquelle muss an sein
    var canRecordAudio: Bool { microphone || systemAudio }

    var canRecord: Bool { hasChoice && (mode != .audio || canRecordAudio) && (mode != .iphone || phoneProblem == nil) }
}

/// Abgedunkelte Bildschirme mit Leiste oben: Art wählen, Ton an/aus, Bereich markieren, ↩ startet, esc bricht ab
@MainActor
final class RecordSelection {
    private let store: DockStore
    private let model: SelectionModel
    private var windows: [SelectionWindow] = []
    private var toolbar: NSPanel?
    private let onDone: (RecordChoice?) -> Void
    private var candidates: [(rect: CGRect, id: CGWindowID)] = []
    private var finished = false
    private var keyMonitor: Any?
    private var toolbarMoved: NSObjectProtocol?
    private let monitor = MicMonitor()
    private var monitorTimer: Timer?
    /// iPhone-Vorschau, solange „iPhone“ gewählt ist
    private var phone: PhonePreview?
    private var phoneObservers: [NSObjectProtocol] = []

    private(set) var choice: RecordChoice? {
        didSet { model.hasChoice = choice != nil; moveToolbarOutOfChoice(); redraw() }
    }
    /// Wo die Leiste gerade steht – liegt sie über der Markierung, bekommt sie einen dunklen Rand
    var toolbarFrame: CGRect? { toolbar?.frame }
    private(set) var hover: CGRect? { didSet { if oldValue != hover { redraw() } } }
    var dragRect: CGRect? { didSet { redraw() } }
    var color: NSColor { RecorderColors.frame(store.config.recorder.frameColor) }
    var mode: RecorderConfig.Mode { model.mode }

    init(store: DockStore, onDone: @escaping (RecordChoice?) -> Void) {
        self.store = store
        self.model = SelectionModel(cfg: store.config.recorder)
        self.onDone = onDone
    }

    func show() {
        candidates = Self.windowCandidates()
        for screen in NSScreen.screens {
            let w = SelectionWindow(screen: screen, selection: self)
            windows.append(w)
            w.orderFrontRegardless()
        }
        restoreLastArea()
        showToolbar()
        updateMonitor()
        // ↩ und esc gelten, egal ob gerade die Leiste oder die Fläche den Tastaturfokus hat
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self else { return event }
                switch event.keyCode {
                case 53: self.escape(); return nil
                case 36, 76: self.confirm(); return nil
                default: return event
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        let main = windows.first { $0.screen == NSScreen.underMouse } ?? windows.first
        main?.makeKey()
        main?.makeFirstResponder(main?.contentView)
        updateHover(at: NSEvent.mouseLocation)
    }

    private func restoreLastArea() {
        if model.mode == .iphone {
            openPhone()
            return
        }
        if model.mode == .audio {
            // Nur Ton: nichts zu wählen – die Leiste erscheint oben auf dem Bildschirm unter der Maus
            let screen = NSScreen.underMouse ?? NSScreen.screens[0]
            let vf = screen.visibleFrame
            choice = RecordChoice(mode: .audio, rect: CGRect(x: vf.midX - 1, y: vf.maxY - 1, width: 2, height: 2), windowID: nil,
                                  displayID: screen.displayID ?? CGMainDisplayID())
            return
        }
        guard model.mode == .area, let last = store.config.recorder.lastArea,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(last) }),
              let id = screen.displayID else { return }
        let r = last.intersection(screen.frame)
        guard r.width >= 16, r.height >= 16 else { return }
        choice = RecordChoice(mode: .area, rect: r, windowID: nil, displayID: id)
    }

    private func showToolbar() {
        let screen = NSScreen.underMouse ?? NSScreen.screens[0]
        let view = SelectionToolbar(model: model,
                                    onMode: { [weak self] in self?.modeChanged() },
                                    onAudio: { [weak self] in self?.audioChanged() },
                                    onPhone: { [weak self] in self?.phoneChanged() },
                                    onRecord: { [weak self] in self?.confirm() },
                                    onCancel: { [weak self] in self?.cancel() })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = KeyablePanel(contentRect: NSRect(x: screen.frame.midX - size.width / 2,
                                                     y: screen.frame.maxY - size.height - 44,
                                                     width: size.width, height: size.height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.orderFrontRegardless()
        toolbar = panel
        toolbarMoved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        moveToolbarOutOfChoice()
    }

    /// Die Leiste soll nicht in der Markierung liegen (sieht sonst aus, als gehöre sie zur Aufnahme):
    /// darüber oder darunter – passt das nicht (ganzer Bildschirm), bleibt sie oben auf demselben Bildschirm
    /// und bekommt einen dunklen Rand. Wegziehen kann man sie jederzeit selbst.
    private func moveToolbarOutOfChoice() {
        guard let toolbar, let rect = choice?.rect else { return }
        let size = toolbar.frame.size
        guard toolbar.frame.insetBy(dx: -8, dy: -8).intersects(rect) else { return }
        let screen = NSScreen.screens.max { $0.frame.intersection(rect).area < $1.frame.intersection(rect).area } ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let x = min(max(rect.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
        var target: NSPoint?
        if rect.maxY + 16 + size.height <= vf.maxY - 8 {
            target = NSPoint(x: x, y: rect.maxY + 16)
        } else if rect.minY - 16 - size.height >= vf.minY + 8 {
            target = NSPoint(x: x, y: rect.minY - 16 - size.height)
        } else {
            target = NSPoint(x: x, y: vf.maxY - size.height - 44)
        }
        guard let target, target != toolbar.frame.origin else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            toolbar.animator().setFrame(NSRect(origin: target, size: size), display: true)
        }
    }

    private func modeChanged() {
        store.config.recorder.mode = model.mode
        if model.mode != .iphone { closePhone() }
        choice = nil
        dragRect = nil
        restoreLastArea()
        updateHover(at: NSEvent.mouseLocation)
    }

    private func saveAudio() {
        store.config.recorder.microphone = model.microphone
        store.config.recorder.systemAudio = model.systemAudio
        store.config.recorder.microphoneID = model.microphoneID
    }

    private func audioChanged() {
        saveAudio()
        updateMonitor()
        DispatchQueue.main.async { [weak self] in self?.fitToolbar() }
    }

    /// Mikrofon an → mithören und als Welle zeigen; aus → Mikrofon sofort freigeben
    private func updateMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        monitor.stop()
        model.preview.reset()
        model.micDenied = false
        guard model.microphone, !finished else { return }
        switch MicMonitor.access({ [weak self] ok in
            guard let self, !self.finished else { return }
            if ok { self.updateMonitor() } else { self.model.micDenied = true; self.fitToolbar() }
        }) {
        case .denied:
            model.micDenied = true
            return
        case .asking:
            return
        case .granted:
            break
        }
        guard monitor.start(deviceID: model.microphoneID) else { return }
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.preview.push(mic: self.monitor.take(), system: 0)
            }
        }
    }

    /// Leiste an geänderten Inhalt anpassen (z. B. Mikrofonname, Hinweis), Mitte beibehalten
    private func fitToolbar() {
        guard let toolbar, let host = toolbar.contentView else { return }
        let size = host.fittingSize
        let old = toolbar.frame
        guard size != old.size else { return }
        toolbar.setFrame(NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height, width: size.width, height: size.height), display: true)
        moveToolbarOutOfChoice()
    }

    // MARK: iPhone

    /// iPhone suchen, Kamera-Freigabe klären, Vorschau öffnen. Taucht ein iPhone erst später auf
    /// (anstecken, entsperren), geht es von selbst weiter.
    private func openPhone() {
        Phones.enable()
        if phoneObservers.isEmpty {
            phoneObservers = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.phonesChanged() }
                }
            }
        }
        model.phones = Phones.all
        if !model.phones.contains(where: { $0.id == model.phoneID }) { model.phoneID = model.phones.first?.id }
        guard !finished, model.mode == .iphone, let id = model.phoneID,
              let device = Phones.devices.first(where: { $0.uniqueID == id }) else {
            model.phoneProblem = nil
            fitToolbar()
            return
        }
        if let phone, phone.source.device.uniqueID == id { return }
        closePhone()
        switch CameraAccess.check({ [weak self] _ in self?.openPhone() }) {
        case .asking:
            model.phoneProblem = "Bitte den Kamera-Zugriff erlauben – darüber gibt macOS den iPhone-Bildschirm frei"
            fitToolbar()
            return
        case .denied:
            model.phoneProblem = "Kamera-Zugriff fehlt: Systemeinstellungen → Datenschutz & Sicherheit → Kamera → Nimble"
            fitToolbar()
            return
        case .granted:
            break
        }
        do {
            let source = try PhoneSource(device: device)
            let screen = NSScreen.underMouse ?? NSScreen.screens[0]
            // Ton des iPhones am Mac hören – nicht bei laufendem Mikrofon (das nähme ihn sonst ein zweites Mal auf)
            let preview = PhonePreview(source: source, screen: screen, playSound: !model.microphone)
            source.start()
            phone = preview
            model.phoneProblem = nil
            choice = RecordChoice(mode: .iphone, rect: preview.panel.frame, windowID: nil,
                                  displayID: screen.displayID ?? CGMainDisplayID(), phone: preview)
        } catch {
            model.phoneProblem = "„\(device.localizedName)“ lässt sich nicht öffnen: \((error as? RecorderError)?.text ?? error.localizedDescription)"
        }
        fitToolbar()
    }

    private func phonesChanged() {
        guard !finished, model.mode == .iphone else { return }
        if let phone, !Phones.devices.contains(where: { $0.uniqueID == phone.source.device.uniqueID }) {
            closePhone()
            choice = nil
        }
        openPhone()
    }

    /// Anderes iPhone gewählt
    private func phoneChanged() {
        if let phone, phone.source.device.uniqueID == model.phoneID { return }
        closePhone()
        choice = nil
        openPhone()
    }

    private func closePhone() {
        phone?.close()
        phone = nil
    }

    // MARK: Maus

    func updateHover(at p: CGPoint) {
        switch model.mode {
        case .area: hover = nil
        case .window: hover = candidates.first { $0.rect.contains(p) }?.rect
        case .screen: hover = NSScreen.screens.first { $0.frame.contains(p) }?.frame
        case .audio, .iphone: hover = nil
        }
    }

    func click(at p: CGPoint) {
        switch model.mode {
        case .area, .audio, .iphone:
            break
        case .window:
            guard let c = candidates.first(where: { $0.rect.contains(p) }) else { return }
            let screen = NSScreen.screens.max { $0.frame.intersection(c.rect).area < $1.frame.intersection(c.rect).area }
            choice = RecordChoice(mode: .window, rect: c.rect, windowID: c.id, displayID: screen?.displayID ?? CGMainDisplayID())
        case .screen:
            guard let s = NSScreen.screens.first(where: { $0.frame.contains(p) }), let id = s.displayID else { return }
            choice = RecordChoice(mode: .screen, rect: s.frame, windowID: nil, displayID: id)
        }
    }

    /// Bereich fertig aufgezogen oder verschoben – auf den Bildschirm mit dem größten Anteil beschränken
    func setArea(_ r: CGRect) {
        guard let screen = NSScreen.screens.max(by: { $0.frame.intersection(r).area < $1.frame.intersection(r).area }),
              let id = screen.displayID else { return }
        let clipped = r.intersection(screen.frame).integral
        guard clipped.width >= 16, clipped.height >= 16 else { return }
        choice = RecordChoice(mode: .area, rect: clipped, windowID: nil, displayID: id)
    }

    // MARK: Ende

    func confirm() {
        guard var choice, !finished, model.canRecord else { return }
        if choice.mode == .area { store.config.recorder.lastArea = choice.rect }
        if let phone { choice.rect = phone.panel.frame }   // Vorschau kann verschoben worden sein
        phone = nil      // die Vorschau gehört jetzt der Aufnahme
        saveAudio()
        close()
        onDone(choice)
    }

    /// esc: Wird gerade gezogen, nur das Ziehen abbrechen (Bereich bleibt, wo er war) – sonst die Auswahl schließen
    func escape() {
        if dragRect != nil {
            windows.forEach { ($0.contentView as? SelectionView)?.abortDrag() }
            dragRect = nil
            return
        }
        cancel()
    }

    func cancel() {
        guard !finished else { return }
        close()
        onDone(nil)
    }

    private func close() {
        finished = true
        closePhone()
        phoneObservers.forEach(NotificationCenter.default.removeObserver)
        phoneObservers = []
        monitorTimer?.invalidate()
        monitorTimer = nil
        monitor.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let toolbarMoved { NotificationCenter.default.removeObserver(toolbarMoved) }
        toolbarMoved = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        toolbar?.orderOut(nil)
        toolbar = nil
    }

    private func redraw() { windows.forEach { $0.contentView?.needsDisplay = true } }

    /// Fenster anderer Apps, vorderstes zuerst (Bildschirmkoordinaten unten links)
    static func windowCandidates() -> [(rect: CGRect, id: CGWindowID)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let b = info[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width >= 60, r.height >= 40 else { return nil }
            return (CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height), id)
        }
    }
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionWindow: NSWindow {
    init(screen: NSScreen, selection: RecordSelection) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
        sharingType = .none
        isReleasedWhenClosed = false
        setFrame(screen.frame, display: false)
        contentView = SelectionView(selection: selection)
    }
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    private weak var selection: RecordSelection?
    private var dragStart: CGPoint?
    private var moveFrom: (point: CGPoint, rect: CGRect)?
    private var resizeFrom: (edges: Edges, rect: CGRect)?
    /// Maus liegt im markierten Bereich (ohne Kanten) – dann leuchtet das ✥ in der Mitte stärker
    private var overArea = false { didSet { if overArea != oldValue { needsDisplay = true } } }

    /// Welche Kanten eines markierten Bereichs gerade gezogen werden (Ecke = zwei Kanten)
    struct Edges: OptionSet, Hashable {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), bottom = Edges(rawValue: 4), top = Edges(rawValue: 8)
    }
    /// So weit neben der Kante greift man sie noch (Punkte)
    static let grip: CGFloat = 8
    static let minSide: CGFloat = 16

    init(selection: RecordSelection) {
        self.selection = selection
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// Kanten, die bei Punkt `p` gegriffen werden – leer, wenn `p` nicht nah an einer Kante liegt
    static func edges(at p: CGPoint, of r: CGRect) -> Edges {
        let g = grip
        guard r.insetBy(dx: -g, dy: -g).contains(p) else { return [] }
        var e: Edges = []
        if abs(p.x - r.minX) <= g { e.insert(.left) } else if abs(p.x - r.maxX) <= g { e.insert(.right) }
        if abs(p.y - r.minY) <= g { e.insert(.bottom) } else if abs(p.y - r.maxY) <= g { e.insert(.top) }
        return e
    }

    /// Bereich, wenn `edges` von `r` aus nach `p` gezogen werden – nie kleiner als 16 × 16
    static func resized(_ r: CGRect, edges: Edges, to p: CGPoint) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if edges.contains(.left) { minX = min(p.x, maxX - minSide) }
        if edges.contains(.right) { maxX = max(p.x, minX + minSide) }
        if edges.contains(.bottom) { minY = min(p.y, maxY - minSide) }
        if edges.contains(.top) { maxY = max(p.y, minY + minSide) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func cursor(for e: Edges) -> NSCursor {
        if e == [.left] || e == [.right] { return .resizeLeftRight }
        if e == [.top] || e == [.bottom] { return .resizeUpDown }
        if #available(macOS 15.0, *) {
            let pos: NSCursor.FrameResizePosition
            switch e {
            case [.left, .top]: pos = .topLeft
            case [.right, .top]: pos = .topRight
            case [.left, .bottom]: pos = .bottomLeft
            default: pos = .bottomRight
            }
            return .frameResize(position: pos, directions: .all)
        }
        return .crosshair
    }

    /// Mauszeiger-Bereiche dürfen sich nicht überlappen (sonst entscheidet macOS zufällig):
    /// innen der normale Pfeil (verschieben zeigt das ✥ in der Mitte), an Kanten und Ecken Pfeile zum Größe-Ändern,
    /// außen Fadenkreuz
    override func resetCursorRects() {
        MainActor.assumeIsolated {
            guard let selection, let window else { return }
            guard selection.mode == .area, let r = selection.choice?.rect else {
                addCursorRect(bounds, cursor: selection.mode == .area ? .crosshair : !selection.mode.picksOnScreen ? .arrow : .pointingHand)
                return
            }
            let local = r.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
            let g = Self.grip
            let outer = local.insetBy(dx: -g, dy: -g)
            // außen: vier Streifen um den Griff-Rand herum
            for strip in [CGRect(x: bounds.minX, y: bounds.minY, width: max(0, outer.minX - bounds.minX), height: bounds.height),
                          CGRect(x: outer.maxX, y: bounds.minY, width: max(0, bounds.maxX - outer.maxX), height: bounds.height),
                          CGRect(x: outer.minX, y: bounds.minY, width: outer.width, height: max(0, outer.minY - bounds.minY)),
                          CGRect(x: outer.minX, y: outer.maxY, width: outer.width, height: max(0, bounds.maxY - outer.maxY))] {
                let s = strip.intersection(bounds)
                if !s.isNull, s.width > 0, s.height > 0 { addCursorRect(s, cursor: .crosshair) }
            }
            let xs = [outer.minX, local.minX + g, local.maxX - g, outer.maxX]
            let ys = [outer.minY, local.minY + g, local.maxY - g, outer.maxY]
            let cols: [Edges] = [.left, [], .right], rows: [Edges] = [.bottom, [], .top]
            for i in 0..<3 {
                for j in 0..<3 {
                    let cell = CGRect(x: xs[i], y: ys[j], width: xs[i + 1] - xs[i], height: ys[j + 1] - ys[j]).intersection(bounds)
                    guard !cell.isNull, cell.width > 0, cell.height > 0 else { continue }
                    let e = cols[i].union(rows[j])
                    addCursorRect(cell, cursor: e.isEmpty ? .arrow : Self.cursor(for: e))
                }
            }
        }
    }

    private func global(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseMoved(with event: NSEvent) {
        let p = global(event)
        selection?.updateHover(at: p)
        // Zeiger selbst setzen: Zeiger-Bereiche gelten nur im aktiven Fenster – nach einem Klick in die Leiste
        // (oder auf einem zweiten Bildschirm) bliebe sonst der falsche Zeiger. Immer derselbe wie in den
        // Zeiger-Bereichen, und die Bereiche nicht bei jeder Bewegung neu anlegen – sonst flackert der Zeiger.
        guard let selection else { return }
        guard selection.mode == .area else {
            overArea = false
            (!selection.mode.picksOnScreen ? NSCursor.arrow : NSCursor.pointingHand).set()
            return
        }
        if let r = selection.choice?.rect {
            let e = Self.edges(at: p, of: r)
            overArea = e.isEmpty && r.contains(p)
            (!e.isEmpty ? Self.cursor(for: e) : overArea ? NSCursor.arrow : NSCursor.crosshair).set()
        } else {
            overArea = false
            NSCursor.crosshair.set()
        }
    }

    override func mouseExited(with event: NSEvent) { overArea = false }

    /// esc während des Ziehens: zurück auf den Stand davor
    func abortDrag() {
        dragStart = nil
        moveFrom = nil
        resizeFrom = nil
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard let selection else { return }
        let p = global(event)
        if selection.mode == .area {
            if let c = selection.choice, c.mode == .area {
                let e = Self.edges(at: p, of: c.rect)
                if !e.isEmpty {
                    resizeFrom = (e, c.rect)
                    return
                }
                if c.rect.contains(p) {
                    moveFrom = (p, c.rect)
                    return
                }
            }
            dragStart = p
        } else if selection.mode.picksOnScreen {
            selection.click(at: p)
            if event.clickCount == 2 { selection.confirm() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let selection else { return }
        let p = global(event)
        if let r = resizeFrom {
            Self.cursor(for: r.edges).set()
            selection.dragRect = Self.resized(r.rect, edges: r.edges, to: p)
        } else if let m = moveFrom {
            selection.dragRect = m.rect.offsetBy(dx: p.x - m.point.x, dy: p.y - m.point.y)
        } else if let a = dragStart {
            selection.dragRect = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let r = selection?.dragRect { selection?.setArea(r) }
        selection?.dragRect = nil
        dragStart = nil
        moveFrom = nil
        resizeFrom = nil
        window?.invalidateCursorRects(for: self)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: selection?.escape()
        case 36, 76: selection?.confirm()
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let selection, let window else { return }
        let origin = window.frame.origin
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }
        // Nur Ton / iPhone: kein Bereich – leicht abgedunkelt, damit Leiste und Vorschau auffallen
        if !selection.mode.picksOnScreen {
            NSColor.black.withAlphaComponent(0.25).setFill()
            bounds.fill()
            return
        }
        let marked = selection.dragRect ?? selection.choice?.rect
        NSColor.black.withAlphaComponent(0.38).setFill()
        let dim = NSBezierPath(rect: bounds)
        if let m = marked {
            dim.append(NSBezierPath(rect: local(m)))
            dim.windingRule = .evenOdd
        }
        dim.fill()

        if let h = selection.hover, h != marked {
            selection.color.withAlphaComponent(0.6).setStroke()
            let path = NSBezierPath(rect: local(h).insetBy(dx: 2, dy: 2))
            path.lineWidth = 2
            path.setLineDash([8, 5], count: 2, phase: 0)
            path.stroke()
            selection.color.withAlphaComponent(0.08).setFill()
            NSBezierPath(rect: local(h)).fill()
        }
        if let m = marked {
            let r = local(m)
            let shadow = NSShadow()
            shadow.shadowColor = selection.color
            shadow.shadowBlurRadius = 10
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            selection.color.setStroke()
            let path = NSBezierPath(rect: r.insetBy(dx: -1.5, dy: -1.5))
            path.lineWidth = 3
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
            // Größe in Punkten
            let label = "\(Int(m.width)) × \(Int(m.height))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                                                        .foregroundColor: NSColor.white]
            let size = label.size(withAttributes: attrs)
            let box = NSRect(x: r.minX, y: r.minY - size.height - 10, width: size.width + 12, height: size.height + 6)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            label.draw(at: NSPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
        }
        // Griffe an Ecken und Kantenmitten: hier zieht man den Bereich größer oder kleiner
        if selection.mode == .area, let m = marked, selection.dragRect == nil || resizeFrom != nil {
            let r = local(m)
            let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                       CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
                       CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
            for pt in pts {
                let h = NSBezierPath(roundedRect: NSRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9), xRadius: 2, yRadius: 2)
                NSColor.white.setFill()
                h.fill()
                selection.color.setStroke()
                h.lineWidth = 1.5
                h.stroke()
            }
        }
        // ✥ in der Mitte zeigt: Bereich innen greifen und verschieben (heller, solange die Maus im Bereich ist)
        if selection.mode == .area, selection.dragRect == nil || moveFrom != nil, let m = marked,
           m.width >= 70, m.height >= 70,
           let symbol = NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: nil)?
               .withSymbolConfiguration(.init(pointSize: 18, weight: .semibold)) {
            let r = local(m)
            let disc = NSRect(x: r.midX - 22, y: r.midY - 22, width: 44, height: 44)
            NSColor.black.withAlphaComponent(overArea || moveFrom != nil ? 0.7 : 0.45).setFill()
            NSBezierPath(ovalIn: disc).fill()
            let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                NSColor.white.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: disc.midX - symbol.size.width / 2, y: disc.midY - symbol.size.height / 2,
                                   width: symbol.size.width, height: symbol.size.height))
        }
        // Leiste liegt in der Markierung (z. B. ganzer Bildschirm): dunkler Rand drumherum zeigt,
        // dass sie nicht mit aufgenommen wird
        if let m = marked, let bar = selection.toolbarFrame, bar.intersects(m) {
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: local(bar.insetBy(dx: -10, dy: -10)), xRadius: 18, yRadius: 18).fill()
        }
    }
}

/// Welle des Mikrofons vor der Aufnahme
struct PreviewWave: View {
    @ObservedObject var levels: AudioLevels
    var body: some View { LevelWave(values: levels.mic).allowsHitTesting(false) }
}

struct SelectionToolbar: View {
    @ObservedObject var model: SelectionModel
    let onMode: () -> Void
    let onAudio: () -> Void
    var onPhone: () -> Void = {}
    let onRecord: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Picker("", selection: $model.mode) {
                    Label("Bereich", systemImage: "rectangle.dashed").tag(RecorderConfig.Mode.area)
                    Label("Fenster", systemImage: "macwindow").tag(RecorderConfig.Mode.window)
                    Label("Bildschirm", systemImage: "display").tag(RecorderConfig.Mode.screen)
                    Label("iPhone", systemImage: "iphone").tag(RecorderConfig.Mode.iphone)
                    Label("Nur Ton", systemImage: "waveform").tag(RecorderConfig.Mode.audio)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: model.mode) { _, _ in onMode() }

                if model.mode == .iphone && model.phones.count > 1 {
                    Picker("", selection: Binding(get: { model.phoneID ?? "" }, set: { model.phoneID = $0 })) {
                        ForEach(model.phones) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Welches Gerät aufgenommen wird")
                    .onChange(of: model.phoneID) { _, _ in onPhone() }
                }

                Divider().frame(height: 20)

                Menu {
                    Picker("Mikrofon", selection: $model.micChoice) {
                        Text("Ohne Mikrofon").tag("off")
                        Divider()
                        Text("Standard von macOS (\(Microphones.name(for: nil)))").tag("default")
                        ForEach(model.devices) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Label(model.micLabel, systemImage: model.microphone ? "mic.fill" : "mic.slash")
                }
                .menuStyle(.button)
                .fixedSize()
                .help("Mikrofon wählen – die Welle daneben zeigt, ob Ton ankommt")
                .onChange(of: model.micChoice) { _, _ in onAudio() }
                if model.microphone {
                    if model.micDenied {
                        Text("nicht freigegeben")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon → Nimble einschalten")
                    } else {
                        PreviewWave(levels: model.preview)
                    }
                }
                Toggle(isOn: $model.systemAudio) {
                    Image(systemName: model.systemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                }
                .toggleStyle(.button)
                .help(model.mode == .iphone ? (model.systemAudio ? "Ton des iPhones wird aufgenommen" : "Ton des iPhones aus")
                      : model.systemAudio ? "Systemton wird aufgenommen (z. B. andere im Meeting)" : "Systemton aus")
                .onChange(of: model.systemAudio) { _, _ in onAudio() }

                Divider().frame(height: 20)

                Button("Abbrechen", action: onCancel)
                Button(action: onRecord) {
                    Label("Aufnehmen", systemImage: "record.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!model.canRecord)
            }
            .fixedSize()
            Text(model.hint + " · esc bricht ab")
                .font(.caption)
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .recorderBarBackground()
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Leuchtender Rahmen um den aufgenommenen Bereich

@MainActor
final class RecordingFrame {
    private let window: NSWindow
    private let border = CALayer()
    private var color: NSColor
    /// Ganzer Bildschirm: Rahmen innen (sonst läge er außerhalb); sonst knapp außen herum
    private let inside: Bool

    init(rect: CGRect, color: NSColor, inside: Bool) {
        self.color = color
        self.inside = inside
        window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.sharingType = .none
        window.isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        window.contentView = view
        border.borderWidth = 3
        border.cornerRadius = 3
        border.shadowOffset = .zero
        border.shadowRadius = 9
        border.masksToBounds = false
        view.layer?.addSublayer(border)
        move(to: rect)
        apply(paused: false)
        window.orderFrontRegardless()
    }

    func move(to rect: CGRect) {
        let pad: CGFloat = 12
        let outer = inside ? rect : rect.insetBy(dx: -pad, dy: -pad)
        window.setFrame(outer, display: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.frame = inside ? CGRect(origin: .zero, size: outer.size).insetBy(dx: 2, dy: 2)
                              : CGRect(origin: .zero, size: outer.size).insetBy(dx: pad - 4, dy: pad - 4)
        CATransaction.commit()
    }

    func setVisible(_ visible: Bool) {
        if visible { window.orderFrontRegardless() } else { window.orderOut(nil) }
    }

    /// Aufnahme: leuchtet und schimmert; Pause: orange, ruhig
    func apply(paused: Bool) {
        let c = paused ? RecorderColors.paused : color
        border.borderColor = c.cgColor
        border.shadowColor = c.cgColor
        border.removeAllAnimations()
        if paused {
            border.shadowOpacity = 0.5
        } else {
            border.shadowOpacity = 1
            let pulse = CABasicAnimation(keyPath: "shadowRadius")
            pulse.fromValue = 4
            pulse.toValue = 12
            pulse.duration = 1.1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            border.add(pulse, forKey: "pulse")
        }
    }

    func close() { window.orderOut(nil) }

    var windowNumber: Int { window.windowNumber }
}

// MARK: - Steuerleiste während und nach der Aufnahme

@MainActor
final class RecordingPillModel: ObservableObject {
    enum Phase: Equatable { case starting, countdown(Int), recording, finishing, saved(URL), failed(String) }
    @Published var phase: Phase = .recording
    @Published var time = "00:00"
    @Published var paused = false
    @Published var micOn = false
    @Published var micName = ""
    @Published var systemOn = false
    /// Während der Aufnahme stumm geschaltet (es wird Stille geschrieben)
    @Published var micMuted = false
    @Published var systemMuted = false
    /// Gewähltes Mikrofon: "default" oder die Kennung des Geräts
    @Published var micChoice = "default"
    var devices: [Microphones.Device] = []
    /// Pegel als Welle – eigenes Objekt, ändert sich zehnmal pro Sekunde
    let levels = AudioLevels()
    @Published var note: String?
    /// Höchstdauer erreicht: Frage „weiter aufnehmen oder beenden?“ (Aufnahme läuft dabei weiter)
    @Published var limitQuestion: LimitQuestion?
    @Published var blink = false        // vom Zeitgeber umgeschaltet (kein @State – Makro fehlt)
    var onPause: () -> Void = {}
    var onStop: () -> Void = {}
    var onMute: (_ mic: Bool) -> Void = { _ in }
    var onContinue: () -> Void = {}
    var onPickMic: (String) -> Void = { _ in }
    var onEdit: (URL) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Transkript einer Tonaufnahme (Sprache: Kennung aus `Transcript.languages`)
    var onTranscript: (URL, String) -> Void = { _, _ in }
    enum TranscriptState: Equatable { case running(Double), done(URL, found: Bool), failed(String) }
    @Published var transcript: TranscriptState?
    /// Fertige Datei ist eine Tonaufnahme (kein Video zum Bearbeiten)
    var isAudio: Bool {
        if case .saved(let url) = phase { return url.pathExtension.lowercased() == "m4a" }
        return false
    }
}

struct RecordingPillView: View {
    @ObservedObject var model: RecordingPillModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch model.phase {
            case .countdown(let n):
                HStack(spacing: 8) {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text("Aufnahme beginnt in \(n) …").monospacedDigit()
                }
            case .starting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Aufnahme startet …")
                }
            case .recording:
                recording
            case .finishing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Aufnahme wird gesichert …")
                }
            case .saved(let url):
                saved(url)
            case .failed(let text):
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { model.onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .frame(width: 300)
            }
            if case .recording = model.phase, let q = model.limitQuestion {
                limitBox(q)
            }
            if let note = model.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                    .frame(width: 300, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .recorderBarBackground()
        .environment(\.colorScheme, .dark)
    }

    private var recording: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.paused ? Color.orange : Color.red)
                .frame(width: 10, height: 10)
                .opacity(model.paused || !model.blink ? 1 : 0.3)
                .animation(.easeInOut(duration: 0.4), value: model.blink)
                .allowsHitTesting(false)
            Text(model.paused ? "Pause \(model.time)" : model.time)
                .monospacedDigit()
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 58, alignment: .leading)
                .padding(.trailing, 6)   // Luft zur Mikrofon-Anzeige, auch bei „Pause 1:02:03“
                .allowsHitTesting(false) // hier greifen verschiebt die Leiste
            HStack(spacing: 0) {
                SourceLevel(levels: model.levels, mic: true, on: model.micOn, muted: model.micMuted, paused: model.paused,
                            help: !model.micOn ? "Ohne Mikrofon aufgenommen"
                                : model.micMuted ? "Mikrofon stumm – klicken zum Einschalten"
                                : "Mikrofon: \(model.micName) – klicken zum Stummschalten") { model.onMute(true) }
                if model.micOn && model.devices.count > 1 { micMenu }
            }
            SourceLevel(levels: model.levels, mic: false, on: model.systemOn, muted: model.systemMuted, paused: model.paused,
                        help: !model.systemOn ? "Ohne Systemton aufgenommen"
                            : model.systemMuted ? "Systemton stumm – klicken zum Einschalten"
                            : "Systemton wird aufgenommen – klicken zum Stummschalten") { model.onMute(false) }
            Button { model.onPause() } label: {
                Image(systemName: model.paused ? "play.fill" : "pause.fill")
            }
            .help(model.paused ? "Fortsetzen" : "Pause")
            Button { model.onStop() } label: {
                Image(systemName: "stop.fill").foregroundStyle(.red)
            }
            .help("Aufnahme beenden und sichern")
        }
    }

    /// Frage bei erreichter Höchstdauer, mit Platzbedarf und freiem Speicher
    private func limitBox(_ q: LimitQuestion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().padding(.bottom, 2)
            Text("Höchstdauer erreicht – weiter aufnehmen?")
                .font(.system(size: 12, weight: .semibold))
            Text("Bisher \(LimitQuestion.bytes(q.soFar)) · weitere \(q.nextMinutes) Min. brauchen ca. \(LimitQuestion.bytes(q.estimate))")
            if let free = q.free, let after = q.freeAfter {
                Text("Frei auf „\(q.volume)“: \(LimitQuestion.bytes(free)) – danach noch ca. \(LimitQuestion.bytes(max(0, after)))")
            }
            if q.tight {
                Text("Das wird knapp: Beim Sichern braucht die Aufnahme kurz noch einmal so viel Platz, und unter 2 GB frei beendet Nimble vorsorglich.")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Ohne Antwort wird in \(q.autoStop) gesichert.")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Beenden und sichern") { model.onStop() }
                    .fixedSize()
                Button("Weiter aufnehmen") { model.onContinue() }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
            }
            .padding(.top, 2)
        }
        .font(.caption)
        .frame(width: 340, alignment: .leading)
    }

    /// ▾ neben dem Mikrofon: anderes Mikrofon wählen, ohne die Aufnahme zu unterbrechen
    private var micMenu: some View {
        Menu {
            Picker("Mikrofon", selection: Binding(get: { model.micChoice }, set: { model.onPickMic($0) })) {
                Text("Standard von macOS (\(Microphones.name(for: nil)))").tag("default")
                ForEach(model.devices) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 4)
        .help("Anderes Mikrofon wählen")
    }

    private func saved(_ url: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text("Aufnahme gesichert").font(.system(size: 12, weight: .semibold))
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200, alignment: .leading)
            }
            if model.isAudio {
                transcriptControls(url)
            } else {
                Button("Bearbeiten") { model.onEdit(url) }
            }
            Button("Im Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button { model.onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
    }

    /// Tonaufnahme: Transkript per Klick (gemerkte Sprache, ▾ für eine andere), danach Text kopieren
    @ViewBuilder private func transcriptControls(_ url: URL) -> some View {
        switch model.transcript {
        case nil:
            if Transcript.isAvailable {
                HStack(spacing: 2) {
                    Button("Transkript") { model.onTranscript(url, Transcript.savedLanguage) }
                        .help("Schreibt ab, was gesagt wurde – ganz auf deinem Mac (\(Transcript.languageName(Transcript.savedLanguage)))")
                    Menu {
                        ForEach(Transcript.languages, id: \.id) { lang in
                            Button("Auf \(lang.name)") { model.onTranscript(url, lang.id) }
                        }
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Transkript in einer anderen Sprache")
                }
            }
        case .running(let p):
            ProgressView(value: p).frame(width: 70)
            Text("Transkript …").font(.caption).foregroundStyle(.secondary)
        case .done(let text, let found):
            if found {
                Button("Text kopieren") {
                    guard let content = try? String(contentsOf: text, encoding: .utf8) else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                }
                .help("Transkript in die Zwischenablage – z. B. für Claude oder ChatGPT")
            } else {
                Text("Keine Sprache erkannt").font(.caption).foregroundStyle(.orange)
            }
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.orange).lineLimit(2).frame(maxWidth: 180, alignment: .leading)
        }
    }
}

/// Was die Frage bei erreichter Höchstdauer zeigt
struct LimitQuestion: Equatable {
    /// Ohne Antwort wird nach dieser Zeit gesichert – eine vergessene Aufnahme soll nicht endlos weiterlaufen
    static let answerTime: TimeInterval = 5 * 60
    var nextMinutes: Int
    /// Größe der Aufnahme bisher
    var soFar: Int64
    /// Geschätzter Platz für weitere `nextMinutes`, nach dem bisherigen Verbrauch je Sekunde
    var estimate: Int64
    /// Jetzt frei auf dem Laufwerk der Aufnahme (nil = unbekannt)
    var free: Int64?
    var volume: String
    var autoStop = "5:00"

    init(elapsed: TimeInterval, soFar: Int64, nextMinutes: Int, free: Int64?, volume: String) {
        self.nextMinutes = nextMinutes
        self.soFar = soFar
        self.estimate = elapsed > 1 ? Int64(Double(soFar) / elapsed * Double(nextMinutes * 60)) : 0
        self.free = free
        self.volume = volume
    }

    var freeAfter: Int64? { free.map { $0 - estimate } }

    /// Reicht der Platz nicht für weitere Minuten + kurze Kopie beim Sichern + 2 GB Reserve (dort beendet Nimble)?
    var tight: Bool {
        guard let free else { return false }
        return free - estimate - (soFar + estimate) < 2_000_000_000
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

/// Symbol der Tonquelle mit kleiner Welle daneben – zeigt während der Aufnahme, dass Ton ankommt.
/// Klick auf das Symbol schaltet die Quelle stumm und wieder ein.
struct SourceLevel: View {
    @ObservedObject var levels: AudioLevels
    let mic: Bool
    let on: Bool
    let muted: Bool
    let paused: Bool
    let help: String
    let onToggle: () -> Void

    private var symbol: String {
        if !on || muted { return mic ? "mic.slash.fill" : "speaker.slash.fill" }
        return mic ? "mic.fill" : "speaker.wave.2.fill"
    }

    var body: some View {
        HStack(spacing: 4) {
            if on {
                Button(action: onToggle) {
                    Image(systemName: symbol)
                        .foregroundStyle(muted ? Color.red : Color.primary)
                        .frame(width: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(help)
                LevelWave(values: mic ? levels.mic : levels.system, active: !paused && !muted)
                    .allowsHitTesting(false)   // hier greifen verschiebt die Leiste
            } else {
                Image(systemName: symbol)
                    .foregroundStyle(.tertiary)
                    .frame(width: 16)
                    .allowsHitTesting(false)
                    .help(help)
            }
        }
    }
}

extension View {
    /// Hintergrund der Aufnahme-Leisten: Glas ab macOS 26, sonst Milchglas. Dahinter greift man die Leiste.
    @ViewBuilder func recorderBarBackground() -> some View {
        if #available(macOS 26.0, *) {
            self.background(WindowDragArea()).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        } else {
            self.background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).overlay(WindowDragArea()))
        }
    }
}

/// Fläche hinter Leisten: mit gedrückter Maustaste verschiebt sie das ganze Fenster (Knöpfe davor bleiben klickbar).
/// `isMovableByWindowBackground` allein reicht nicht – SwiftUI-Inhalte nehmen den Mausklick selbst an.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Kleines Fenster für die Steuerleiste: nicht im Video, auf allen Spaces, mit der Maus verschiebbar
@MainActor
final class RecordingPill {
    let model = RecordingPillModel()
    private let panel: NSPanel
    private var closeTask: Task<Void, Never>?
    private var changes: AnyCancellable?

    init() {
        let host = NSHostingView(rootView: RecordingPillView(model: model))
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 44),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Inhalt wächst (z. B. „Pause 12:34“, Stunden, Hinweis) → Fenster sofort mitwachsen lassen,
        // sonst wird die Zeit abgeschnitten und überlappt die Mikrofon-Anzeige
        changes = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.layout() } }
        }
    }

    /// Unter den Bereich, sonst darüber, sonst innen unten – immer ganz auf dem Bildschirm
    func place(near rect: CGRect) {
        layout()
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        var y = rect.minY - size.height - 20
        if y < vf.minY + 8 { y = rect.maxY + 20 }
        if y + size.height > vf.maxY - 8 { y = max(vf.minY + 24, rect.minY + 24) }
        let x = min(max(rect.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.orderFrontRegardless()
    }

    /// Größe an den Inhalt anpassen, Mitte beibehalten
    func layout() {
        guard let host = panel.contentView else { return }
        let size = host.fittingSize
        let old = panel.frame
        guard size != old.size else { return }
        let origin = old.width > 0 && panel.isVisible ? NSPoint(x: old.midX - size.width / 2, y: old.minY) : old.origin
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func set(_ phase: RecordingPillModel.Phase) {
        model.phase = phase
        DispatchQueue.main.async { [weak self] in self?.layout() }
        closeTask?.cancel()
        if case .saved = phase {
            scheduleClose()
        }
    }

    /// Fertig-Anzeige schließt sich nach 15 s – nicht, solange ein Transkript läuft
    func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    /// Offen lassen (z. B. während das Transkript läuft)
    func holdOpen() { closeTask?.cancel() }

    func close() {
        closeTask?.cancel()
        panel.orderOut(nil)
    }

    var windowNumber: Int { panel.windowNumber }
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
