import AppKit
import UniformTypeIdentifiers

/// Inhalt einer Sicherungsdatei: alle Einstellungen (Docks samt Position, Design, Kürzel, Module)
/// und die Textbausteine. Nicht enthalten: Verlauf der Zwischenablage und Bilder (privat, groß)
/// sowie die Bewegungs-Statistik.
struct DostBackup: Codable {
    var format = "dost-einstellungen"
    var formatVersion = 1
    var appVersion: String
    var created: Date
    var config: AppConfig
    var snippets: [ClipItem]
}

/// Einstellungen sichern, laden und zurücksetzen (Reiter „Allgemein“)
@MainActor
enum SettingsTransfer {

    // MARK: Sichern

    static func export() {
        NSApp.activate(ignoringOtherApps: true)
        let clips = ClipboardStore.shared
        clips.loadIfNeeded()
        let backup = DostBackup(appVersion: Updater.currentVersion, created: Date(),
                                config: DockStore.shared.config,
                                snippets: clips.pinned.filter { $0.kind == .text })

        let panel = NSSavePanel()
        panel.title = "Dost-Einstellungen sichern"
        panel.message = "Docks mit Position und Design, Kürzel, Module und Textbausteine. Der Verlauf der Zwischenablage wird nicht gesichert."
        panel.prompt = "Sichern"
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "Dost-Einstellungen \(day).json"
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(backup).write(to: url, options: .atomic)
            info("Einstellungen gesichert",
                 "\(backup.config.docks.count) Docks und \(backup.snippets.count) Textbausteine liegen jetzt in „\(url.lastPathComponent)“. Auf einem anderen Mac oder nach einer Neuinstallation: Einstellungen → Allgemein → „Einstellungen laden …“.")
        } catch {
            info("Sichern nicht möglich", error.localizedDescription, warning: true)
        }
    }

    // MARK: Laden

    static func `import`(controller: DockController) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Dost-Einstellungen laden"
        panel.message = "Wähle eine gesicherte Datei „Dost-Einstellungen ….json“ (oder eine alte „docks.json“)."
        panel.prompt = "Laden"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var config: AppConfig
        var snippets: [ClipItem] = []
        if let backup = try? decoder.decode(DostBackup.self, from: data), backup.format == "dost-einstellungen" {
            config = backup.config
            snippets = backup.snippets
        } else if let raw = try? JSONDecoder().decode(AppConfig.self, from: data), !raw.docks.isEmpty {
            config = raw   // alte docks.json direkt aus „Application Support/Dost“
        } else {
            info("Datei nicht erkannt", "Das ist keine Sicherung von Dost.", warning: true)
            return
        }

        let alert = NSAlert()
        alert.messageText = "Einstellungen aus „\(url.lastPathComponent)“ laden?"
        alert.informativeText = "Deine aktuellen Docks und Einstellungen werden durch \(config.docks.count) Docks aus der Datei ersetzt."
            + (snippets.isEmpty ? "" : " \(snippets.count) Textbausteine werden ergänzt (vorhandene bleiben).")
        alert.addButton(withTitle: "Laden")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Gerätebezogenes bleibt, wie es auf diesem Mac ist
        let current = DockStore.shared.config
        config.loginItemOffered = current.loginItemOffered
        config.welcomeShown = true
        config.version = max(config.version, current.version)
        apply(config, controller: controller)
        mergeSnippets(snippets)
    }

    // MARK: Zurücksetzen

    /// Nur die Docks durch neue Vorschläge aus dem macOS-Dock ersetzen (Design und Rest bleiben)
    static func resetDocks(controller: DockController) {
        guard confirm("Docks neu vorschlagen?",
                      "Deine Docks werden durch neue Vorschläge aus den Apps im macOS-Dock ersetzt. Design, Zwischenablage und Module bleiben. Tipp: vorher „Einstellungen sichern …“.",
                      button: "Neu vorschlagen") else { return }
        var config = DockStore.shared.config
        config.docks = DockStore.freshConfig().docks
        apply(config, controller: controller)
    }

    /// Alle Einstellungen auf Anfang (Textbausteine, Verlauf und Statistik bleiben)
    static func resetAll(controller: DockController) {
        guard confirm("Alle Einstellungen zurücksetzen?",
                      "Docks, Design, Kürzel und Module gehen auf Anfang, die Docks werden neu aus dem macOS-Dock vorgeschlagen. Textbausteine, Verlauf der Zwischenablage und Bewegungs-Statistik bleiben erhalten. Tipp: vorher „Einstellungen sichern …“.",
                      button: "Zurücksetzen") else { return }
        var config = DockStore.freshConfig()
        config.loginItemOffered = DockStore.shared.config.loginItemOffered
        config.welcomeShown = true
        apply(config, controller: controller)
    }

    // MARK: Hilfsfunktionen

    private static func apply(_ config: AppConfig, controller: DockController) {
        DockStore.shared.config = config
        DockStore.shared.save()
        controller.sync(forcePosition: true)
        SettingsSelection.shared.id = config.docks.first?.id ?? SettingsSelection.allDocks
    }

    private static func mergeSnippets(_ snippets: [ClipItem]) {
        guard !snippets.isEmpty else { return }
        let clips = ClipboardStore.shared
        clips.loadIfNeeded()
        for var item in snippets where !clips.pinned.contains(where: { $0.text == item.text && $0.abbreviation == item.abbreviation }) {
            item.id = UUID()
            clips.pinned.append(item)
        }
        clips.save()
    }

    private static func confirm(_ title: String, _ text: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Abbrechen")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func info(_ title: String, _ text: String, warning: Bool = false) {
        let alert = NSAlert()
        if warning { alert.alertStyle = .warning }
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
