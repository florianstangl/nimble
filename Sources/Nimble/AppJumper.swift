import AppKit
import ApplicationServices

/// Springt per Tastenkürzel zu einer App: Der Mauszeiger landet mitten auf ihrem Fenster
/// (auch auf einem anderen Bildschirm), die App kommt nach vorn. Ihr Fenster wird nicht verschoben.
@MainActor
enum AppJumper {

    static func jump(to bundleID: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated }) else {
            // Läuft nicht → starten (der Mauszeiger springt dann beim nächsten Mal)
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            } else {
                NSSound.beep()
            }
            return
        }
        if app.isHidden { app.unhide() }

        guard AXIsProcessTrusted() else {
            // Ohne „Bedienungshilfen“ kennt Nimble die Fenster nicht – wie ein Klick aufs Dock-Symbol
            reopen(app)
            return
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let window = bestWindow(of: axApp)
        guard let window else {
            // Kein Fenster offen (z. B. Finder nach ×): wie ein Klick aufs Dock-Symbol – die App öffnet eins
            reopen(app)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                MainActor.assumeIsolated {
                    if let w = bestWindow(of: axApp), let f = frame(of: w) { warp(to: f) }
                }
            }
            return
        }
        // minimiertes Fenster zurückholen, dann nach vorn
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        // nach vorn holen: über die Bedienungshilfen (zuverlässig, auch wenn Nimble selbst nicht aktiv ist)
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app.activate()

        if let frame = frame(of: window) {
            // kurz warten, bis macOS die App vorn hat – sonst springt der Zeiger, bevor sie bereit ist
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                MainActor.assumeIsolated { warp(to: frame) }
            }
        }
    }

    private static func warp(to frame: CGRect) {
        CGWarpMouseCursorPosition(CGPoint(x: frame.midX, y: frame.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// App „neu öffnen“ wie beim Klick aufs Dock-Symbol: holt sie nach vorn und öffnet ein Fenster,
    /// falls keins da ist (bzw. holt ein minimiertes zurück)
    private static func reopen(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else { app.activate(); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    /// Fenster, mit dem man zuletzt gearbeitet hat: fokussiert, sonst Hauptfenster, sonst das erste sichtbare,
    /// sonst ein minimiertes. Nur echte Fenster – der Schreibtisch des Finders zählt nicht.
    static func bestWindow(of app: AXUIElement) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = value as! AXUIElement
                if isRealWindow(window), !isMinimized(window), frame(of: window) != nil { return window }
            }
        }
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = (list as? [AXUIElement])?.filter(isRealWindow) else { return nil }
        let visible = windows.filter { !isMinimized($0) && frame(of: $0) != nil }
        return visible.first ?? windows.first { isMinimized($0) }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }

    /// Normales Fenster oder Dialog – nicht Schreibtisch, Paletten oder sonstige Flächen
    private static func isRealWindow(_ element: AXUIElement) -> Bool {
        guard string(element, kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = string(element, kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }

    private static func isMinimized(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &value)
        return (value as? Bool) == true
    }

    /// Fensterrahmen in globalen Koordinaten (Ursprung oben links, wie CGWarpMouseCursorPosition)
    private static func frame(of window: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posValue, let sizeValue else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        guard size.width > 20, size.height > 20 else { return nil }
        return CGRect(origin: pos, size: size)
    }

    // MARK: Apps zur Auswahl

    struct Candidate: Identifiable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    /// Laufende Apps mit Fenstern (ohne Nimble), alphabetisch
    static func runningApps() -> [Candidate] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> Candidate? in
                guard let bid = app.bundleIdentifier, bid != own, seen.insert(bid).inserted else { return nil }
                return Candidate(bundleID: bid, name: app.localizedName ?? bid)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }
}
