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
}

@MainActor
final class SelectionModel: ObservableObject {
    @Published var mode: RecorderConfig.Mode
    @Published var hasChoice = false
    @Published var microphone: Bool
    @Published var systemAudio: Bool
    @Published var microphoneID: String?
    let devices = Microphones.all

    init(cfg: RecorderConfig) {
        mode = cfg.mode
        microphone = cfg.microphone
        systemAudio = cfg.systemAudio
        microphoneID = cfg.microphoneID
    }

    var hint: String {
        switch mode {
        case .area: return hasChoice ? "Bereich verschieben oder neu aufziehen · ↩ aufnehmen" : "Bereich mit der Maus aufziehen"
        case .window: return hasChoice ? "↩ aufnehmen · anderes Fenster anklicken" : "Fenster anklicken"
        case .screen: return hasChoice ? "↩ aufnehmen" : "Bildschirm anklicken"
        }
    }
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
        // ↩ und esc gelten, egal ob gerade die Leiste oder die Fläche den Tastaturfokus hat
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self else { return event }
                switch event.keyCode {
                case 53: self.cancel(); return nil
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
                                    onAudio: { [weak self] in self?.saveAudio() },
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

    // MARK: Maus

    func updateHover(at p: CGPoint) {
        switch model.mode {
        case .area: hover = nil
        case .window: hover = candidates.first { $0.rect.contains(p) }?.rect
        case .screen: hover = NSScreen.screens.first { $0.frame.contains(p) }?.frame
        }
    }

    func click(at p: CGPoint) {
        switch model.mode {
        case .area:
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
        guard let choice, !finished else { return }
        if choice.mode == .area { store.config.recorder.lastArea = choice.rect }
        saveAudio()
        close()
        onDone(choice)
    }

    func cancel() {
        guard !finished else { return }
        close()
        onDone(nil)
    }

    private func close() {
        finished = true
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
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() {
        MainActor.assumeIsolated {
            guard let selection, let window else { return }
            addCursorRect(bounds, cursor: selection.mode == .area ? .crosshair : .pointingHand)
            // Vorhandenen Bereich greifen und verschieben
            if selection.mode == .area, let r = selection.choice?.rect {
                let local = r.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY).intersection(bounds)
                if !local.isNull { addCursorRect(local, cursor: .openHand) }
            }
        }
    }

    private func global(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseMoved(with event: NSEvent) {
        selection?.updateHover(at: global(event))
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard let selection else { return }
        let p = global(event)
        if selection.mode == .area {
            if let c = selection.choice, c.mode == .area, c.rect.contains(p) {
                moveFrom = (p, c.rect)
            } else {
                dragStart = p
            }
        } else {
            selection.click(at: p)
            if event.clickCount == 2 { selection.confirm() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let selection else { return }
        let p = global(event)
        if let m = moveFrom {
            NSCursor.closedHand.set()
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
        window?.invalidateCursorRects(for: self)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: selection?.cancel()
        case 36, 76: selection?.confirm()
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let selection, let window else { return }
        let origin = window.frame.origin
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }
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
        // Leiste liegt in der Markierung (z. B. ganzer Bildschirm): dunkler Rand drumherum zeigt,
        // dass sie nicht mit aufgenommen wird
        if let m = marked, let bar = selection.toolbarFrame, bar.intersects(m) {
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: local(bar.insetBy(dx: -10, dy: -10)), xRadius: 18, yRadius: 18).fill()
        }
    }
}

struct SelectionToolbar: View {
    @ObservedObject var model: SelectionModel
    let onMode: () -> Void
    let onAudio: () -> Void
    let onRecord: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Picker("", selection: $model.mode) {
                    Label("Bereich", systemImage: "rectangle.dashed").tag(RecorderConfig.Mode.area)
                    Label("Fenster", systemImage: "macwindow").tag(RecorderConfig.Mode.window)
                    Label("Bildschirm", systemImage: "display").tag(RecorderConfig.Mode.screen)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: model.mode) { _, _ in onMode() }

                Divider().frame(height: 20)

                Toggle(isOn: $model.microphone) {
                    Image(systemName: model.microphone ? "mic.fill" : "mic.slash")
                }
                .toggleStyle(.button)
                .help(model.microphone ? "Mikrofon: \(Microphones.name(for: model.microphoneID))" : "Mikrofon aus")
                .onChange(of: model.microphone) { _, _ in onAudio() }
                if model.microphone && model.devices.count > 1 {
                    Picker("", selection: $model.microphoneID) {
                        Text("Standard").tag(String?.none)
                        ForEach(model.devices) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 170)
                    .onChange(of: model.microphoneID) { _, _ in onAudio() }
                }
                Toggle(isOn: $model.systemAudio) {
                    Image(systemName: model.systemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                }
                .toggleStyle(.button)
                .help(model.systemAudio ? "Systemton wird aufgenommen (z. B. andere im Meeting)" : "Systemton aus")
                .onChange(of: model.systemAudio) { _, _ in onAudio() }

                Divider().frame(height: 20)

                Button("Abbrechen", action: onCancel)
                Button(action: onRecord) {
                    Label("Aufnehmen", systemImage: "record.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!model.hasChoice)
            }
            .fixedSize()
            Text(model.hint + " · esc bricht ab")
                .font(.caption)
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).overlay(WindowDragArea()))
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
    @Published var micLevel: Float = 0
    @Published var systemLevel: Float = 0
    @Published var note: String?
    @Published var blink = false        // vom Zeitgeber umgeschaltet (kein @State – Makro fehlt)
    var onPause: () -> Void = {}
    var onStop: () -> Void = {}
    var onEdit: (URL) -> Void = { _ in }
    var onClose: () -> Void = {}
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
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).overlay(WindowDragArea()))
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
            source(on: model.micOn, icon: "mic.fill", off: "mic.slash", level: model.micLevel,
                   help: model.micOn ? "Mikrofon: \(model.micName)" : "Mikrofon aus")
            source(on: model.systemOn, icon: "speaker.wave.2.fill", off: "speaker.slash", level: model.systemLevel,
                   help: model.systemOn ? "Systemton wird aufgenommen" : "Systemton aus")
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

    private func source(on: Bool, icon: String, off: String, level: Float, help: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: on ? icon : off)
                .foregroundStyle(on ? .primary : .tertiary)
                .frame(width: 16)
            if on {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(level > 0.9 ? Color.red : Color.green)
                            .frame(width: max(2, g.size.width * CGFloat(min(1, sqrt(level)))))
                    }
                }
                .frame(width: 34, height: 5)
            }
        }
        .help(help)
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
            Button("Bearbeiten") { model.onEdit(url) }
            Button("Im Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button { model.onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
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
            closeTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled else { return }
                self?.close()
            }
        }
    }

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
