import AppKit
import ApplicationServices

/// Findet über die Bedienungshilfen das Eingabefeld der vorderen App und setzt den Cursor hinein.
/// Nötig z. B. für Slack: Nach einem Channelwechsel liegt der Fokus oft auf einer Nachricht oder in einem
/// offenen Thread – Buchstaben wären dort Kurzbefehle (A = merken, E = bearbeiten …).
/// Gelesen werden nur Art und Lage der Elemente, nie Inhalte. Läuft im Hintergrund, weil der Baum groß sein kann.
enum FieldFinder {
    struct Field { let element: AXUIElement; let frame: CGRect }

    /// Apps auf Chromium-Basis (Slack, Teams, VS Code …) bauen den Baum erst auf Anfrage auf
    static func setTree(_ on: Bool, pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString,
                                     (on ? kCFBooleanTrue : kCFBooleanFalse)!)
    }

    /// Sucht das Feld (bis `timeout` Sekunden), setzt den Cursor hinein und prüft, ob er dort steht
    static func focus(pid: pid_t, timeout: Double = 12, trace: @escaping @Sendable (String) -> Void = { _ in }) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            setTree(true, pid: pid)
            let end = Date().addingTimeInterval(timeout)
            var tries = 0
            repeat {
                let found = fields(pid: pid)
                trace("Textfelder: " + found.map { "x\(Int($0.frame.minX)) y\(Int($0.frame.minY)) \(Int($0.frame.width))×\(Int($0.frame.height))" }.joined(separator: " | "))
                if let field = best(found) {
                    AXUIElementSetAttributeValue(field.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if isFocused(field.element, pid: pid) { trace("Cursor gesetzt"); return true }
                    tries += 1
                    // Fenster nach vorn, dann noch einmal; manche Apps nehmen den Fokus nur per Mausklick an
                    raise(pid: pid)
                    if tries == 2 || tries == 6 {
                        click(field.frame, pid: pid)
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        if isFocused(field.element, pid: pid) { trace("Cursor per Klick gesetzt"); return true }
                    }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            } while Date() < end
            return false
        }.value
    }

    /// Steht der Cursor (noch) in dem Feld, das `best` wählen würde?
    static func stillFocused(pid: pid_t) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let field = best(fields(pid: pid)) else { return false }
            return isFocused(field.element, pid: pid)
        }.value
    }

    /// Das linke Feld gewinnt (rechts liegen Threads und Seitenleisten), bei gleicher Spalte das untere
    static func best(_ fields: [Field]) -> Field? {
        fields.filter { $0.frame.width >= 150 && $0.frame.height >= 14 }.min { a, b in
            abs(a.frame.minX - b.frame.minX) > 40 ? a.frame.minX < b.frame.minX : a.frame.maxY > b.frame.maxY
        }
    }

    /// Textlänge und Cursorposition des aktiven Felds – nur zum Vergleich „hat sich etwas getan?“, nie der Inhalt.
    /// nil = die App gibt darüber keine Auskunft
    static func state(pid: pid_t) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let field = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return nil }
            var count: CFTypeRef?, range: CFTypeRef?
            AXUIElementCopyAttributeValue(field, kAXNumberOfCharactersAttribute as CFString, &count)
            AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &range)
            var r = CFRange(location: -1, length: 0)
            if let range, CFGetTypeID(range) == AXValueGetTypeID() { AXValueGetValue(range as! AXValue, .cfRange, &r) }
            let n = (count as? NSNumber)?.intValue
            return n == nil && r.location < 0 ? nil : "\(n ?? -1)/\(r.location)"
        }.value
    }

    /// Text direkt an der Cursorposition einsetzen, ganz ohne Tastendrücke
    static func insert(_ text: String, pid: pid_t) async {
        await Task.detached(priority: .userInitiated) {
            guard let field = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return }
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        }.value
    }

    // MARK: Baum lesen

    static func fields(pid: pid_t) -> [Field] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return [] }
        let names = [kAXRoleAttribute, kAXChildrenAttribute] as CFArray
        let leaves: Set<String> = [kAXStaticTextRole, kAXImageRole, kAXButtonRole, kAXMenuButtonRole]
        var queue = [window], result: [Field] = [], i = 0
        let end = Date().addingTimeInterval(4)
        while i < queue.count, i < 20_000, Date() < end {
            let el = queue[i]
            i += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, names, [], &values) == .success,
                  let list = values as? [AnyObject], list.count == 2 else { continue }
            let role = list[0] as? String ?? ""
            if role == kAXTextAreaRole {
                if let f = frame(el) { result.append(Field(element: el, frame: f)) }
                continue
            }
            if leaves.contains(role) { continue }
            if let children = list[1] as? [AXUIElement] { queue.append(contentsOf: children) }
        }
        return result
    }

    private static func isFocused(_ field: AXUIElement, pid: pid_t) -> Bool {
        guard let now = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(now, field)
    }

    private static func element(_ el: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let found = value as! AXUIElement
        AXUIElementSetMessagingTimeout(found, 1.5)      // eine hängende App darf das Makro nicht festhalten
        return found
    }

    private static func frame(_ el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private static func raise(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    /// Klick in das Feld, danach steht der Zeiger wieder, wo er war
    private static func click(_ frame: CGRect, pid: pid_t) {
        let before = CGEvent(source: nil)?.location
        let point = CGPoint(x: frame.midX, y: frame.midY)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            if CGPreflightPostEventAccess() { event?.post(tap: .cghidEventTap) } else { event?.postToPid(pid) }
        }
        if CGPreflightPostEventAccess(), let before { CGWarpMouseCursorPosition(before) }
    }
}
