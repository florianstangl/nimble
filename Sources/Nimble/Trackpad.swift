import AppKit
import Carbon

// MARK: - Gesten

/// Touchpad-Gesten, die macOS nie (4-Finger-Tipp) oder nur auf Wunsch (Drei-Finger-Gesten) belegt.
/// Bewusst keine Zwei-Finger-Gesten, kein Vier-Finger-Wischen, kein Kneifen: die gehören macOS
/// und lassen sich nicht abfangen – Nimble sieht die Finger nur mit (siehe `TrackpadListener`).
enum TrackpadGesture: String, CaseIterable {
    case swipe3Up, swipe3Down, swipe3Left, swipe3Right, tap3, tap4

    var label: String {
        switch self {
        case .swipe3Up: return "3 Finger ↑"
        case .swipe3Down: return "3 Finger ↓"
        case .swipe3Left: return "3 Finger ←"
        case .swipe3Right: return "3 Finger →"
        case .tap3: return "3-Finger-Tipp"
        case .tap4: return "4-Finger-Tipp"
        }
    }

    /// Wofür macOS diese Geste gerade selbst nutzt (nil = frei). Liest nur die Trackpad-Einstellungen.
    var systemUse: String? {
        let drag = TrackpadSystemSettings.value("TrackpadThreeFingerDrag", default: 0) != 0
        switch self {
        case .swipe3Up, .swipe3Down:
            if TrackpadSystemSettings.value("TrackpadThreeFingerVertSwipeGesture", default: 2) != 0 {
                return "Mission Control bzw. App-Exposé"
            }
            return drag ? "Ziehen mit drei Fingern" : nil
        case .swipe3Left, .swipe3Right:
            if TrackpadSystemSettings.value("TrackpadThreeFingerHorizSwipeGesture", default: 2) != 0 {
                return "Wechsel zwischen Vollbild-Apps bzw. Seiten"
            }
            return drag ? "Ziehen mit drei Fingern" : nil
        case .tap3:
            if TrackpadSystemSettings.value("TrackpadThreeFingerTapGesture", default: 0) != 0 { return "Nachschlagen" }
            return drag ? "Ziehen mit drei Fingern" : nil
        case .tap4:
            return nil
        }
    }
}

/// Liest die Trackpad-Einstellungen von macOS (eingebautes und Magic Trackpad), schreibt nie.
enum TrackpadSystemSettings {
    static let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]

    /// Höchster Wert aus beiden Bereichen; fehlt der Schlüssel überall, gilt der Standard von macOS
    static func value(_ key: String, default fallback: Int) -> Int {
        let values = domains.compactMap { domain -> Int? in
            guard let raw = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else { return nil }
            if let n = raw as? NSNumber { return n.intValue }
            return nil
        }
        return values.max() ?? fallback
    }
}

// MARK: - Erkennung (reine Rechnung, ohne Gerät prüfbar)

/// Erkennt aus den Fingerlagen je Bild (0…1, Ursprung unten links) eine `TrackpadGesture`.
/// Ein „Durchgang“ reicht vom ersten aufgesetzten bis zum letzten abgehobenen Finger; je Durchgang höchstens eine Geste.
struct TrackpadGestureRecognizer {
    struct Touch { var id: Int32; var x: Float; var y: Float }

    /// Wischweg in Trackpad-Höhen (x wird mit `aspect` umgerechnet, damit links/rechts gleich weit ist wie hoch/runter)
    static let swipeDistance: Float = 0.16
    static let aspect: Float = 1.6
    /// Tipp: alle Finger nach höchstens so vielen Sekunden wieder weg, kaum bewegt
    static let tapMaxTime: Double = 0.35
    static let tapMaxMove: Float = 0.05

    private var startTime: Double?
    private var maxCount = 0
    private var clicked = false
    private var done = false
    private var firstSeen: [Int32: (Float, Float)] = [:]
    private var maxMove: Float = 0
    private var baseCount = 0
    private var baseline: (Float, Float) = (0, 0)

    /// Ein Bild auswerten. `pressed` = Trackpad gerade gedrückt (echter Klick) – dann ist es keine Geste.
    mutating func frame(_ touches: [Touch], time: Double, pressed: Bool) -> TrackpadGesture? {
        guard !touches.isEmpty else { return finish(at: time) }
        if startTime == nil { startTime = time }
        if pressed { clicked = true }
        maxCount = max(maxCount, touches.count)
        for t in touches {
            if let first = firstSeen[t.id] {
                let dx = (t.x - first.0) * Self.aspect, dy = t.y - first.1
                maxMove = max(maxMove, (dx * dx + dy * dy).squareRoot())
            } else {
                firstSeen[t.id] = (t.x, t.y)
            }
        }
        let center = Self.centroid(touches)
        // Fingerzahl geändert (Finger landen nie ganz gleichzeitig) → ab hier neu messen
        if touches.count != baseCount {
            baseCount = touches.count
            baseline = center
            return nil
        }
        // Wischen nur mit genau drei Fingern, und nur wenn nie ein vierter dabei war (Vier-Finger-Gesten von macOS)
        guard !done, !clicked, touches.count == 3, maxCount == 3 else { return nil }
        let dx = (center.0 - baseline.0) * Self.aspect, dy = center.1 - baseline.1
        let ax = abs(dx), ay = abs(dy)
        guard max(ax, ay) >= Self.swipeDistance else { return nil }
        // eindeutige Richtung verlangen, schräg zählt nicht
        if ax >= ay * 1.5 { done = true; return dx > 0 ? .swipe3Right : .swipe3Left }
        if ay >= ax * 1.5 { done = true; return dy > 0 ? .swipe3Up : .swipe3Down }
        return nil
    }

    private mutating func finish(at time: Double) -> TrackpadGesture? {
        defer { self = TrackpadGestureRecognizer() }
        guard let startTime, !done, !clicked,
              time - startTime <= Self.tapMaxTime, maxMove <= Self.tapMaxMove else { return nil }
        switch maxCount {
        case 3: return .tap3
        case 4: return .tap4
        default: return nil
        }
    }

    private static func centroid(_ touches: [Touch]) -> (Float, Float) {
        var x: Float = 0, y: Float = 0
        for t in touches { x += t.x; y += t.y }
        let n = Float(touches.count)
        return (x / n, y / n)
    }
}

// MARK: - Finger mitlesen (MultitouchSupport)

/// Liest die Finger auf dem Trackpad über Apples interne Bibliothek MultitouchSupport mit (wie BetterTouchTool & Co.).
/// Nur lesen: Gesten lassen sich damit nicht verschlucken – darum bietet Nimble nur Gesten an, die macOS frei lässt.
/// Die Bibliothek wird zur Laufzeit geladen; fehlt sie oder ändert Apple sie, bleiben Gesten einfach aus.
/// Es wird nichts gespeichert: jedes Bild geht nur durch den `TrackpadGestureRecognizer`.
final class TrackpadListener: @unchecked Sendable {
    static let shared = TrackpadListener()

    typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias StopFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

    private struct API {
        let createList: CreateList
        let register: Register
        let unregister: Register
        let start: StartFn
        let stop: StopFn
    }

    /// Länge eines Fingers im Speicher und Lage der gelesenen Felder (seit Jahren unverändert)
    static let touchStride = 96
    static let offsetID = 16, offsetState = 20, offsetX = 32, offsetY = 36

    private let api: API? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
        else { return nil }
        let names: [String] = ["MTDeviceCreateList", "MTRegisterContactFrameCallback",
                               "MTUnregisterContactFrameCallback", "MTDeviceStart", "MTDeviceStop"]
        let symbols = names.map { dlsym(h, $0) }
        guard symbols.allSatisfy({ $0 != nil }) else { return nil }
        return API(createList: unsafeBitCast(symbols[0], to: CreateList.self),
                   register: unsafeBitCast(symbols[1], to: Register.self),
                   unregister: unsafeBitCast(symbols[2], to: Register.self),
                   start: unsafeBitCast(symbols[3], to: StartFn.self),
                   stop: unsafeBitCast(symbols[4], to: StopFn.self))
    }()

    private let lock = NSLock()
    private var recognizer = TrackpadGestureRecognizer()
    private var devices: [AnyObject] = []
    /// Wird mit Geste und den gerade gehaltenen ⌃⌥⇧⌘ (Carbon) aufgerufen – auf dem Hauptthread
    var onGesture: (@MainActor (TrackpadGesture, Int) -> Void)?

    /// Bibliothek da und mindestens ein Trackpad angeschlossen
    var hasTrackpad: Bool {
        guard let api, let list = api.createList()?.takeRetainedValue() else { return false }
        return CFArrayGetCount(list) > 0
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return !devices.isEmpty }

    /// Startet das Mitlesen auf allen Trackpads (neu, damit später angeschlossene dazukommen)
    @discardableResult
    func start() -> Bool {
        stop()
        guard let api, let list = api.createList()?.takeRetainedValue() else { return false }
        let found = list as [AnyObject]
        for device in found {
            let p = Unmanaged.passUnretained(device).toOpaque()
            api.register(p, trackpadFrameCallback)
            _ = api.start(p, 0)
        }
        lock.lock()
        devices = found
        recognizer = TrackpadGestureRecognizer()
        lock.unlock()
        return !found.isEmpty
    }

    func stop() {
        lock.lock()
        let old = devices
        devices = []
        lock.unlock()
        guard let api else { return }
        for device in old {
            let p = Unmanaged.passUnretained(device).toOpaque()
            api.unregister(p, trackpadFrameCallback)
            _ = api.stop(p)
        }
    }

    /// Ein Bild vom Gerät (Hintergrund-Thread der Bibliothek)
    func frame(_ raw: UnsafeMutableRawPointer?, count: Int, time: Double) {   // intern: Prüfprogramme füttern es direkt
        var touches: [TrackpadGestureRecognizer.Touch] = []
        if let raw, count > 0, count <= 20 {
            touches.reserveCapacity(count)
            for i in 0..<count {
                let p = raw.advanced(by: i * Self.touchStride)
                let state = p.load(fromByteOffset: Self.offsetState, as: Int32.self)
                guard state == 3 || state == 4 else { continue }      // 3 = setzt auf, 4 = liegt auf
                touches.append(.init(id: p.load(fromByteOffset: Self.offsetID, as: Int32.self),
                                     x: p.load(fromByteOffset: Self.offsetX, as: Float.self),
                                     y: p.load(fromByteOffset: Self.offsetY, as: Float.self)))
            }
        }
        let pressed = CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
        lock.lock()
        let gesture = devices.isEmpty ? nil : recognizer.frame(touches, time: time, pressed: pressed)
        lock.unlock()
        guard let gesture else { return }
        let mods = Self.carbonModifiers(CGEventSource.flagsState(.combinedSessionState))
        DispatchQueue.main.async {
            MainActor.assumeIsolated { TrackpadListener.shared.onGesture?(gesture, mods) }
        }
    }

    static func carbonModifiers(_ flags: CGEventFlags) -> Int {
        var mods = 0
        if flags.contains(.maskControl) { mods |= controlKey }
        if flags.contains(.maskAlternate) { mods |= optionKey }
        if flags.contains(.maskShift) { mods |= shiftKey }
        if flags.contains(.maskCommand) { mods |= cmdKey }
        return mods
    }
}

private func trackpadFrameCallback(device: UnsafeMutableRawPointer?, touches: UnsafeMutableRawPointer?,
                                   count: Int32, time: Double, frame: Int32) -> Int32 {
    TrackpadListener.shared.frame(touches, count: Int(count), time: time)
    return 0
}

// MARK: - Kürzel mit Geste

/// Verbindet Gesten mit Kürzeln (wie `MouseHotKeys` für Maustasten). Das Mitlesen läuft nur, solange
/// mindestens ein Kürzel eine Geste nutzt oder gerade eine Geste aufgenommen wird.
@MainActor
final class TrackpadGestures {
    static let shared = TrackpadGestures()

    private var bindings: [HotKeyManager.Binding] = []
    private var recorder: (@MainActor (TrackpadGesture, Int) -> Void)?
    private var wakeObserver: NSObjectProtocol?

    private init() {
        TrackpadListener.shared.onGesture = { gesture, mods in
            TrackpadGestures.shared.fire(gesture, modifiers: mods)
        }
    }

    var isActive: Bool { TrackpadListener.shared.isRunning }

    func update(_ new: [HotKeyManager.Binding]) {
        bindings = new
        refresh()
    }

    /// Nächste Geste an `take` geben statt ein Kürzel auszulösen
    func startRecording(_ take: @escaping @MainActor (TrackpadGesture, Int) -> Void) {
        recorder = take
        refresh()
    }

    func stopRecording() {
        guard recorder != nil else { return }
        recorder = nil
        refresh()
    }

    func fire(_ gesture: TrackpadGesture, modifiers: Int) {
        if let recorder { recorder(gesture, modifiers); return }
        bindings.first(where: { $0.gesture == gesture && $0.modifiers == modifiers })?.handler()
    }

    private func refresh() {
        let wanted = !bindings.isEmpty || recorder != nil
        if wanted {
            if !TrackpadListener.shared.isRunning { TrackpadListener.shared.start() }
            // Nach dem Ruhezustand liefern die Geräte nichts mehr – neu starten (findet auch neue Trackpads)
            if wakeObserver == nil {
                wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        if TrackpadGestures.shared.wakeObserver != nil { TrackpadListener.shared.start() }
                    }
                }
            }
        } else {
            TrackpadListener.shared.stop()
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
        }
    }
}
