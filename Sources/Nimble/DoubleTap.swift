import AppKit
import ApplicationServices
import SwiftUI

/// Erkennt zweimal kurz hintereinander dieselbe Taste (z. B. „xx“ oder zweimal Strg) – zum Öffnen der Zwischenablage.
/// Jede andere Taste, eine gehaltene Taste oder ein Mausklick dazwischen zählt nicht.
struct DoubleTapDetector {
    /// Sondertasten, die allein doppelt getippt werden (⌘ und fn nicht: macOS nutzt sie z. B. fürs Diktieren)
    static let modifiers: [String: NSEvent.ModifierFlags] = ["ctrl": .control, "option": .option, "shift": .shift]
    /// Wählbare Tasten: Sondertasten und Buchstaben, die im Deutschen und Englischen kaum doppelt vorkommen
    static let choices = ["ctrl", "option", "shift", "x", "q", "y", "j", "v", "k"]
    static let window: TimeInterval = 0.3
    /// Sondertaste: höchstens so lange gedrückt und so viel Abstand zwischen beiden Tipps
    static let modifierHold: TimeInterval = 0.25
    static let modifierWindow: TimeInterval = 0.4

    static func isModifier(_ key: String) -> Bool { modifiers[key] != nil }

    static func label(_ key: String) -> String {
        switch key {
        case "ctrl": return "⌃ ⌃  Strg"
        case "option": return "⌥ ⌥  Option"
        case "shift": return "⇧ ⇧  Umschalt"
        default: return "\(key.uppercased()) \(key.uppercased())"
        }
    }

    private var last: (keyCode: UInt16, at: TimeInterval)?
    private var modifierDown: TimeInterval?
    private var lastModifierTap: TimeInterval?

    /// Normale Taste gedrückt: true, wenn das der zweite Tipp war. Bei einer Sondertaste als Ziel
    /// unterbricht jede normale Taste den Doppeltipp (Strg + C ist kein Tipp auf Strg).
    mutating func key(_ chars: String?, keyCode: UInt16, flags: NSEvent.ModifierFlags,
                      isRepeat: Bool, at time: TimeInterval, target: String) -> Bool {
        let mods = flags.intersection([.command, .control, .option])
        guard !Self.isModifier(target), !isRepeat, mods.isEmpty, chars?.lowercased() == target else {
            reset()
            return false
        }
        if let last, last.keyCode == keyCode, time - last.at < Self.window {
            self.last = nil
            return true
        }
        last = (keyCode, time)
        return false
    }

    /// Sondertasten geändert: true, wenn die gewählte Sondertaste gerade zum zweiten Mal kurz losgelassen wurde
    mutating func flags(_ flags: NSEvent.ModifierFlags, at time: TimeInterval, target: String) -> Bool {
        guard let want = Self.modifiers[target] else { return false }
        let f = flags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if f == want {
            modifierDown = time
            return false
        }
        if f.isEmpty, let down = modifierDown {
            modifierDown = nil
            guard time - down < Self.modifierHold else {
                lastModifierTap = nil
                return false
            }
            if let tap = lastModifierTap, time - tap < Self.modifierWindow {
                lastModifierTap = nil
                return true
            }
            lastModifierTap = time
            return false
        }
        // andere Sondertaste dazu (z. B. ⌃⌥) oder losgelassen ohne Tipp
        reset()
        return false
    }

    mutating func reset() {
        last = nil
        modifierDown = nil
        lastModifierTap = nil
    }

    /// Steht der Cursor gerade in einem Textfeld? Nur dann werden die getippten Buchstaben wieder gelöscht –
    /// sonst könnte ⌫ z. B. in Mail eine ausgewählte Nachricht löschen.
    static func focusIsText() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)      // hängende App bremst das Öffnen nicht aus
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.3)
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if let role = role as? String, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            return true
        }
        var range: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success
    }
}

/// Auswahl der Taste für den Doppeltipp (Einstellungen und Einrichtung)
struct DoubleTapPicker: View {
    @Binding var key: String?

    var body: some View {
        Picker("Auch durch Doppeltipp auf", selection: $key) {
            Text("Aus").tag(String?.none)
            Divider()
            ForEach(DoubleTapDetector.choices, id: \.self) { k in
                Text(DoubleTapDetector.label(k)).tag(String?.some(k))
                if k == "shift" { Divider() }
            }
        }
    }
}
