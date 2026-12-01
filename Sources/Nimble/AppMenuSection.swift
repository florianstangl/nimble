import AppKit
import ObjectiveC

/// Oberer Teil im Rechtsklick-Menü eines App-Symbols, wie im macOS-Dock: läuft die App, „Ausblenden“ und
/// „Beenden“ (mit ⌥ „Sofort beenden“), sonst „Öffnen“. Wird bei jedem Öffnen des Menüs neu gebaut,
/// weil das Menü selbst nur beim Aufbau des Docks entsteht.
@MainActor
final class AppMenuSection: NSObject, NSMenuDelegate {
    static let tag = 0x4E494D   // markiert die Einträge dieses Abschnitts
    private static var key: UInt8 = 0

    let appURL: URL

    private init(appURL: URL) {
        self.appURL = appURL
    }

    /// Hängt den Abschnitt an ein Menü (das Menü hält ihn fest)
    static func attach(to menu: NSMenu, appURL: URL) {
        let section = AppMenuSection(appURL: appURL)
        objc_setAssociatedObject(menu, &key, section, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        menu.delegate = section
    }

    /// Laufende Instanzen genau dieser App (gleicher Ort)
    var running: [NSRunningApplication] {
        let path = appURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == path }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.filter { $0.tag == Self.tag }.forEach(menu.removeItem)
        let apps = running
        var entries: [NSMenuItem] = []
        func entry(_ title: String, _ action: Selector) -> NSMenuItem {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
            mi.target = self
            mi.tag = Self.tag
            mi.keyEquivalentModifierMask = []
            return mi
        }
        if apps.isEmpty {
            entries.append(entry("Öffnen", #selector(openApp)))
        } else {
            let hidden = apps.allSatisfy(\.isHidden)
            entries.append(entry(hidden ? "Einblenden" : "Ausblenden", #selector(toggleHidden)))
            // Der Finder lässt sich im macOS-Dock auch nicht beenden
            if !apps.contains(where: { $0.bundleIdentifier == "com.apple.finder" }) {
                entries.append(entry("Beenden", #selector(quit)))
                let force = entry("Sofort beenden", #selector(forceQuit))
                force.keyEquivalentModifierMask = [.option]
                force.isAlternate = true   // erscheint statt „Beenden“, solange ⌥ gedrückt ist
                entries.append(force)
            }
        }
        // Trennstrich nur, wenn das restliche Menü nicht schon mit einem beginnt
        if menu.items.first?.isSeparatorItem == false {
            let sep = NSMenuItem.separator()
            sep.tag = Self.tag
            entries.append(sep)
        }
        for (i, mi) in entries.enumerated() { menu.insertItem(mi, at: i) }
    }

    @objc func openApp() {
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func toggleHidden() {
        let apps = running
        if apps.allSatisfy(\.isHidden) {
            apps.forEach { $0.unhide() }
        } else {
            apps.forEach { $0.hide() }
        }
    }

    /// Wie „Beenden“ im macOS-Dock: Die App darf nachfragen (z. B. ungesicherte Dokumente)
    @objc func quit() {
        running.forEach { $0.terminate() }
    }

    /// Wie ⌥ + „Sofort beenden“ im macOS-Dock: ohne Rückfrage, ungesicherte Änderungen gehen verloren
    @objc func forceQuit() {
        running.forEach { $0.forceTerminate() }
    }
}
