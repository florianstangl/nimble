import AppKit
import AVFoundation
import CoreMediaIO

/// iPhone oder iPad per Kabel als Aufnahme-Quelle – dieselbe Technik wie QuickTime („Neue Video-Aufnahme“ → iPhone).
/// macOS bietet den Bildschirm eines angeschlossenen, entsperrten und „vertrauten“ Geräts als Kamera mit Bild und Ton an.
enum Phones {
    struct Device: Identifiable, Hashable { let id: String; let name: String }

    /// iPhone-Bildschirme tauchen erst auf, wenn ein Programm danach fragt (gilt nur für Nimble selbst).
    /// Danach meldet macOS sie nach ein, zwei Sekunden per `AVCaptureDevice.wasConnectedNotification`.
    static func enable() { _ = enableOnce }

    private static let enableOnce: Void = {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
    }()

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: nil, position: .unspecified).devices
            .filter { $0.hasMediaType(.muxed) && $0.modelID == "iOS Device" }
    }

    static var all: [Device] { devices.map { Device(id: $0.uniqueID, name: $0.localizedName) } }
}

/// Ein geöffnetes iPhone: eine Sitzung für Vorschau, Ton am Mac und – während der Aufnahme – die Daten für
/// `RecordingEngine`. So muss das Gerät zwischen Auswahl und Aufnahme nicht neu starten (dauert sonst Sekunden).
final class PhoneSource: @unchecked Sendable {
    let session = AVCaptureSession()
    let device: AVCaptureDevice
    let input: AVCaptureDeviceInput
    let previewLayer: AVCaptureVideoPreviewLayer
    private let speaker = AVCaptureAudioPreviewOutput()
    private let control = DispatchQueue(label: "de.florian.nimble.phone")

    init(device: AVCaptureDevice) throws {
        self.device = device
        input = try AVCaptureDeviceInput(device: device)
        previewLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        previewLayer.videoGravity = .resizeAspect
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw RecorderError.message("Das iPhone ist gerade von einem anderen Programm belegt.") }
        session.addInputWithNoConnections(input)
        if let port = port(.video) {
            let c = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewLayer)
            if session.canAddConnection(c) { session.addConnection(c) }
        }
        // Solange das iPhone als Quelle dient, gibt es seinen Ton an den Mac ab – hier wird er hörbar
        if let port = port(.audio), session.canAddOutput(speaker) {
            session.addOutputWithNoConnections(speaker)
            let c = AVCaptureConnection(inputPorts: [port], output: speaker)
            if session.canAddConnection(c) { session.addConnection(c) }
        }
    }

    func port(_ type: AVMediaType) -> AVCaptureInput.Port? { input.ports.first { $0.mediaType == type } }

    var hasAudio: Bool { port(.audio) != nil }

    /// Ton des iPhones über den Mac abspielen (aus, wenn das Mikrofon mitläuft – sonst nimmt es ihn ein zweites Mal auf)
    var playsOnMac: Bool {
        get { speaker.volume > 0 }
        set { speaker.volume = newValue ? 1 : 0 }
    }

    /// Pixelgröße des iPhone-Bilds (ändert sich beim Drehen)
    var dimensions: CGSize? {
        guard let desc = port(.video)?.formatDescription ?? device.activeFormat.formatDescription as CMFormatDescription? else { return nil }
        let d = CMVideoFormatDescriptionGetDimensions(desc)
        return d.width > 0 && d.height > 0 ? CGSize(width: Int(d.width), height: Int(d.height)) : nil
    }

    /// Zeitstempel der Sitzung in Rechnerzeit (darin rechnet `RecordingEngine` Pausen)
    func hostTime(_ t: CMTime) -> CMTime {
        guard let clock = session.synchronizationClock else { return t }
        return CMSyncConvertTime(t, from: clock, to: CMClockGetHostTimeClock())
    }

    /// `startRunning` blockiert – nie auf der Haupt-Warteschlange
    func start() { control.async { [session] in if !session.isRunning { session.startRunning() } } }
    func stop() { control.async { [session] in session.stopRunning() } }

    /// Sitzung umbauen (Ausgänge, Mikrofon) – nur hierüber: Starten, Anhalten und Umbauen laufen so nacheinander
    /// auf `control`. Gleichzeitig (Anhalten der Vorschau + Abbauen der Aufnahme) bricht AVFoundation mit einer
    /// Ausnahme ab. Nicht von der Haupt-Warteschlange aufrufen (wartet auf ein laufendes `startRunning`).
    func configure<T>(_ work: (AVCaptureSession) throws -> T) rethrows -> T {
        try control.sync {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            return try work(session)
        }
    }
}

/// Kamera-Freigabe (für iPhone-Bildschirme nötig, wie bei QuickTime)
enum CameraAccess {
    enum State { case granted, asking, denied }

    @MainActor
    static func check(_ asked: @escaping @MainActor (Bool) -> Void) -> State {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in Task { @MainActor in asked(ok) } }
            return .asking
        default: return .denied
        }
    }
}

/// Live-Bild des iPhones – während der Auswahl und der Aufnahme, frei verschiebbar
@MainActor
final class PhonePreview {
    let source: PhoneSource
    let panel: NSPanel
    private let soundButton: NSButton
    private var formatObserver: NSObjectProtocol?
    private let soundTarget = ButtonTarget()

    init(source: PhoneSource, screen: NSScreen, playSound: Bool) {
        self.source = source
        panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.cornerRadius = 22
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        source.previewLayer.frame = view.bounds
        source.previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(source.previewLayer)

        soundButton = NSButton(title: "", target: nil, action: nil)
        soundButton.bezelStyle = .circular
        soundButton.isBordered = false
        soundButton.wantsLayer = true
        soundButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        soundButton.layer?.cornerRadius = 14
        soundButton.contentTintColor = .white
        soundButton.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        soundButton.isHidden = !source.hasAudio
        view.addSubview(soundButton)
        panel.contentView = view

        source.playsOnMac = playSound
        soundTarget.action = { [weak self] in
            guard let self else { return }
            self.source.playsOnMac.toggle()
            self.updateSoundButton()
        }
        soundButton.target = soundTarget
        soundButton.action = #selector(ButtonTarget.fire)
        updateSoundButton()

        fit(on: screen, centered: true)
        // Drehen des iPhones ändert das Seitenverhältnis – Fenster mitdrehen
        if let port = source.port(.video) {
            formatObserver = NotificationCenter.default.addObserver(forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification,
                                                                    object: port, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fit(on: self.panel.screen ?? NSScreen.screens[0], centered: false)
                }
            }
        }
        panel.orderFrontRegardless()
    }

    private func updateSoundButton() {
        let on = source.playsOnMac
        soundButton.image = NSImage(systemSymbolName: on ? "speaker.wave.2.fill" : "speaker.slash.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        soundButton.toolTip = on ? "Ton des iPhones am Mac hören – aus, wenn das Mikrofon mitläuft und du keine Kopfhörer trägst"
                                 : "Ton des iPhones am Mac hören (aufgenommen wird er so oder so)"
    }

    /// Größe nach dem Seitenverhältnis des iPhones: hochkant etwa 60 % der Bildschirmhöhe
    private func fit(on screen: NSScreen, centered: Bool) {
        let vf = screen.visibleFrame
        let dims = source.dimensions ?? CGSize(width: 1179, height: 2556)
        let aspect = dims.width / dims.height
        var size: CGSize
        if aspect < 1 {
            let h = min(680, vf.height * 0.62)
            size = CGSize(width: h * aspect, height: h)
        } else {
            let w = min(900, vf.width * 0.6)
            size = CGSize(width: w, height: w / aspect)
        }
        size = CGSize(width: size.width.rounded(), height: size.height.rounded())
        let old = panel.frame
        var origin = centered || old.width == 0
            ? NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2 - 30)
            : NSPoint(x: old.midX - size.width / 2, y: old.midY - size.height / 2)
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
        origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        soundButton.setFrameOrigin(NSPoint(x: size.width - 40, y: size.height - 40))
    }

    /// Während der Aufnahme: über normalen Fenstern, aber unter Menüs und Leisten
    func lower() { panel.level = .floating }

    func close() {
        if let formatObserver { NotificationCenter.default.removeObserver(formatObserver) }
        formatObserver = nil
        panel.orderOut(nil)
        source.stop()
    }
}

/// Ziel für AppKit-Knöpfe mit Closure
@MainActor
final class ButtonTarget: NSObject {
    var action: () -> Void = {}
    @objc func fire() { action() }
}
