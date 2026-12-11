import AppKit
import Carbon

/// Kürzel aus einer Maustaste (Mausrad-Klick, Zurück/Vor-Tasten, weitere Zusatztasten), allein oder mit ⌃ ⌥ ⇧ ⌘.
/// Carbon kennt keine Maustasten, darum lauscht hier ein Event-Tap mit. Passt eine Kombination,
/// wird der Klick verschluckt (z. B. blättert der Browser nicht zurück). Braucht „Bedienungshilfen“.
/// Die Umschalttasten müssen genau passen: Ist der Mausrad-Klick allein belegt, bleibt ⌘ + Mausrad-Klick frei.
@MainActor
final class MouseHotKeys {
    static let shared = MouseHotKeys()

    private var bindings: [HotKeyManager.Binding] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Tasten, deren Loslassen ebenfalls verschluckt wird (der Druck wurde schon verschluckt)
    private var swallowed = Set<Int>()
    private var retryTimer: Timer?

    /// true, wenn das Abfangen läuft (false = Berechtigung fehlt noch)
    var isActive: Bool { tap != nil }

    func update(_ new: [HotKeyManager.Binding]) {
        bindings = new
        if bindings.isEmpty { removeTap() } else { installTap() }
    }

    private func installTap() {
        guard tap == nil else { return }
        let mask = (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                          callback: mouseHotKeyTapCallback, userInfo: nil) else {
            // ohne „Bedienungshilfen“ geht es nicht – regelmäßig erneut versuchen
            scheduleRetry()
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        retryTimer?.invalidate()
        retryTimer = nil
    }

    private func removeTap() {
        retryTimer?.invalidate()
        retryTimer = nil
        swallowed.removeAll()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let me = MouseHotKeys.shared
                guard !me.bindings.isEmpty else { me.retryTimer?.invalidate(); me.retryTimer = nil; return }
                if AXIsProcessTrusted() { me.installTap() }
            }
        }
    }

    /// true = Ereignis verschlucken
    func handle(type: CGEventType, event: CGEvent) -> Bool {   // intern statt fileprivate: Prüfprogramme rufen es direkt
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .otherMouseDown:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            let mods = Self.carbonModifiers(event.flags)
            guard let binding = bindings.first(where: { $0.mouseButton == button && $0.modifiers == mods })
            else { return false }
            swallowed.insert(button)
            let handler = binding.handler
            DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
            return true
        case .otherMouseUp:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            return swallowed.remove(button) != nil
        default:
            return false
        }
    }

    private static func carbonModifiers(_ flags: CGEventFlags) -> Int {
        var mods = 0
        if flags.contains(.maskControl) { mods |= controlKey }
        if flags.contains(.maskAlternate) { mods |= optionKey }
        if flags.contains(.maskShift) { mods |= shiftKey }
        if flags.contains(.maskCommand) { mods |= cmdKey }
        return mods
    }
}

/// C-Rückruf des Event-Taps (läuft auf dem Haupt-Runloop)
private func mouseHotKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                    refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let swallow = MainActor.assumeIsolated { MouseHotKeys.shared.handle(type: type, event: event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
