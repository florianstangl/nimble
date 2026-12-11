import Carbon
import AppKit

/// Globale Tastenkürzel über die Carbon-Schnittstelle.
/// Braucht keine Bedienungshilfen-Berechtigung.
@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    struct Binding {
        let keyCode: Int
        let modifiers: Int
        var mouseButton: Int? = nil
        var gesture: TrackpadGesture? = nil
        let handler: @MainActor () -> Void

        init(keyCode: Int, modifiers: Int, mouseButton: Int? = nil, gesture: TrackpadGesture? = nil,
             handler: @escaping @MainActor () -> Void) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.mouseButton = mouseButton
            self.gesture = gesture
            self.handler = handler
        }

        init(combo: HotKeyCombo, handler: @escaping @MainActor () -> Void) {
            self.init(keyCode: combo.keyCode, modifiers: combo.modifiers, mouseButton: combo.mouseButton,
                      gesture: combo.trackpadGesture, handler: handler)
        }

        /// Kürzel mit unbekannter Geste (aus einer neueren Version) – zählt nicht
        var isUsable: Bool { gesture != nil || keyCode >= 0 || mouseButton != nil }
    }

    /// Gewünschte Kürzel je Modul (z. B. "docks", "clipboard")
    private var desired: [String: [Binding]] = [:]
    private var handlers: [UInt32: @MainActor () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false

    /// Während ein Kürzel aufgenommen wird, sind alle Kürzel aus
    var suspended = false {
        didSet { if oldValue != suspended { rebuild() } }
    }

    func set(group: String, bindings: [Binding]) {
        desired[group] = bindings
        rebuild()
    }

    func clear(group: String) {
        guard desired[group] != nil else { return }
        desired[group] = nil
        rebuild()
    }

    private func rebuild() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        handlers.removeAll()
        let all = desired.values.flatMap { $0 }.filter(\.isUsable)
        // Kombinationen mit Maustaste kennt Carbon nicht – die fängt MouseHotKeys ab, Gesten TrackpadGestures
        MouseHotKeys.shared.update(suspended ? [] : all.filter { $0.mouseButton != nil })
        TrackpadGestures.shared.update(suspended ? [] : all.filter { $0.gesture != nil })
        guard !suspended else { return }
        installHandlerIfNeeded()
        for binding in all where binding.mouseButton == nil && binding.gesture == nil {
            let id = nextID
            nextID += 1
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: OSType(0x444F_5354), id: id) // "NIMBLE"
            let status = RegisterEventHotKey(UInt32(binding.keyCode), UInt32(binding.modifiers), hotKeyID,
                                             GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { continue }
            handlers[id] = binding.handler
            refs.append(ref)
        }
    }

    func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            if status == noErr {
                let id = hotKeyID.id
                Task { @MainActor in HotKeyManager.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// Carbon-Konstanten für Dateien, die Carbon nicht importieren.
enum HotKeyLabels {
    static let control = controlKey
    static let option = optionKey
    static let shift = shiftKey
    static let command = cmdKey

    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    static let specialKeys: [Int: String] = [
        kVK_Space: "Leertaste", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟"
    ]
}
