import AppKit
import ApplicationServices

/// Liest die Kennzeichen (rote Zahlen/Punkte) aus dem echten macOS-Dock.
/// Das Dock stellt sie über die Bedienungshilfen als "AXStatusLabel" bereit.
/// Voraussetzung: Nimble hat die Berechtigung „Bedienungshilfen“ und die App liegt
/// im echten Dock (laufende Apps sind dort automatisch).
@MainActor
final class BadgeMonitor {
    static let shared = BadgeMonitor()

    /// Pfad der App → Kennzeichen-Text
    private(set) var badges: [String: String] = [:]
    var onChange: (@MainActor () -> Void)?
    private var timer: Timer?

    static var hasPermission: Bool { AXIsProcessTrusted() }

    /// Zeigt den macOS-Dialog für die Bedienungshilfen-Berechtigung
    static func requestPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 2.5, repeats: true) { _ in
                MainActor.assumeIsolated { BadgeMonitor.shared.poll() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            poll()
        } else {
            timer?.invalidate()
            timer = nil
            update([:])
        }
    }

    func badge(forAppPath path: String) -> String? {
        badges[URL(fileURLWithPath: path).standardizedFileURL.path]
    }

    func poll() {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else {
            update([:])
            return
        }
        let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
        var result: [String: String] = [:]
        for list in children(of: dockElement) {
            for item in children(of: list) {
                guard let label = string(item, "AXStatusLabel"), !label.isEmpty,
                      let url = url(item, kAXURLAttribute as String) else { continue }
                result[url.standardizedFileURL.path] = label
            }
        }
        update(result)
    }

    private func update(_ new: [String: String]) {
        guard new != badges else { return }
        badges = new
        onChange?()
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return [] }
        return array
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func url(_ element: AXUIElement, _ attribute: String) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return nil }
        if let nsurl = value as? NSURL { return nsurl as URL }
        if let s = value as? String { return URL(string: s) }
        return nil
    }
}
