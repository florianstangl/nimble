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
            // Ohne „Bedienungshilfen“ kennt Dost die Fenster nicht – dann nur nach vorn holen
            app.activate()
            return
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let window = bestWindow(of: axApp)
        if let window {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        // nach vorn holen: über die Bedienungshilfen (zuverlässig, auch wenn Dost selbst nicht aktiv ist)
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app.activate()

        if let window, let frame = frame(of: window) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            // kurz warten, bis macOS die App vorn hat – sonst springt der Zeiger, bevor sie bereit ist
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                CGWarpMouseCursorPosition(center)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
    }

    /// Fenster, mit dem man zuletzt gearbeitet hat: fokussiert, sonst Hauptfenster, sonst das erste sichtbare
    private static func bestWindow(of app: AXUIElement) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = value as! AXUIElement
                if frame(of: window) != nil { return window }
            }
        }
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = list as? [AXUIElement] else { return nil }
        let visible = windows.filter { w in
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &minimized)
            return (minimized as? Bool) != true && frame(of: w) != nil
        }
        return visible.first ?? windows.first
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

    /// Laufende Apps mit Fenstern (ohne Dost), alphabetisch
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
