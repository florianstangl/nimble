import AppKit
import ApplicationServices
import SwiftUI

/// Erkennt zweimal kurz hintereinander dieselbe Taste (z. B. „xx“) – zum Öffnen der Zwischenablage.
/// Jede andere Taste, eine gehaltene Taste oder ein Mausklick dazwischen zählt nicht.
struct DoubleTapDetector {
    /// Wählbare Tasten: Buchstaben, die im Deutschen und Englischen kaum doppelt vorkommen
    static let choices = ["x", "q", "y", "j", "v", "k"]
    static let window: TimeInterval = 0.3

    private var last: (keyCode: UInt16, at: TimeInterval)?

    /// true, wenn dieser Tastendruck der zweite Tipp war
    mutating func key(_ chars: String?, keyCode: UInt16, flags: NSEvent.ModifierFlags,
                      isRepeat: Bool, at time: TimeInterval, target: String) -> Bool {
        let mods = flags.intersection([.command, .control, .option])
        guard !isRepeat, mods.isEmpty, chars?.lowercased() == target else {
            last = nil
            return false
        }
        if let last, last.keyCode == keyCode, time - last.at < Self.window {
            self.last = nil
            return true
        }
        last = (keyCode, time)
        return false
    }

    mutating func reset() { last = nil }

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
                Text("\(k.uppercased()) \(k.uppercased())").tag(String?.some(k))
            }
        }
    }
}
