import AppKit
import UniformTypeIdentifiers

/// Inhalt einer Sicherungsdatei: alle Einstellungen (Docks samt Position, Design, Kürzel, Module)
/// und die Textbausteine. Nicht enthalten: Verlauf der Zwischenablage und Bilder (privat, groß)
/// (Die Bewegungs-Statistik liegt seit 0.33 in der App „Puls“.)
struct NimbleBackup: Codable {
    var format = "nimble-einstellungen"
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
        let backup = NimbleBackup(appVersion: Updater.currentVersion, created: Date(),
                                config: DockStore.shared.config,
                                snippets: clips.pinned.filter { $0.kind == .text })

        let panel = NSSavePanel()
        panel.title = "Nimble-Einstellungen sichern"
        panel.message = "Docks mit Position und Design, Kürzel, Module, Makros und Textbausteine. Der Verlauf der Zwischenablage wird nicht gesichert."
        panel.prompt = "Sichern"
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "Nimble-Einstellungen \(day).json"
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
        panel.title = "Nimble-Einstellungen laden"
        panel.message = "Wähle eine gesicherte Datei „Nimble-Einstellungen ….json“ (oder eine alte „docks.json“)."
        panel.prompt = "Laden"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var config: AppConfig
        var snippets: [ClipItem] = []
        if let backup = try? decoder.decode(NimbleBackup.self, from: data), ["nimble-einstellungen", "dost-einstellungen"].contains(backup.format) {
            config = backup.config
            snippets = backup.snippets
        } else if let raw = try? JSONDecoder().decode(AppConfig.self, from: data), !raw.docks.isEmpty {
            config = raw   // alte docks.json direkt aus „Application Support/Nimble“
        } else {
            info("Datei nicht erkannt", "Das ist keine Sicherung von Nimble.", warning: true)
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
        config.setupDone = true
        config.version = max(config.version, current.version)
        // Makros wie Textbausteine ergänzen, vorhandene bleiben
        config.macros = current.macros + config.macros.filter { m in !current.macros.contains { $0.id == m.id } }
        apply(config, controller: controller)
        mergeSnippets(snippets)
    }

    // MARK: macOS-Dock aufteilen / zurücksetzen

    /// Anzahl der Docks, die aus der Aufteilung stammen
    static var splitCount: Int { DockStore.shared.config.docks.filter(\.fromSplit).count }

    /// Spiegelt die Apps des macOS-Docks in thematische Docks. Eine frühere Aufteilung wird ersetzt,
    /// selbst angelegte Docks bleiben. Das macOS-Dock wird nicht verändert.
    /// `lock`: in der Einrichtung beim ersten Start – Neue verschieben oder entfernen so nicht aus Versehen Symbole
    static func splitMacDock(controller: DockController, lock: Bool = false) {
        let store = DockStore.shared
        var config = store.config
        config.docks.removeAll(where: \.fromSplit)
        // Vorhandene, sichtbare Docks bleiben frei – die neuen Leisten kommen nicht darüber
        let occupied = controller.visibleFrames(of: Set(config.docks.map(\.id)))
        var docks = AppFinder.suggestedDocks(style: config.globalStyle, avoiding: occupied)
        guard !docks.isEmpty else {
            info("Keine Apps gefunden", "Im macOS-Dock wurden keine Apps gefunden, die Nimble aufteilen könnte.", warning: true)
            return
        }
        var taken: [HotKeyCombo] = config.docks.compactMap(\.hotKey)
        for i in docks.indices {
            let free = (1...9).lazy.compactMap { HotKeyCombo.controlOptionDigit($0) }.first { !taken.contains($0) }
            docks[i].hotKey = free
            if let free { taken.append(free) }
        }
        config.docks.append(contentsOf: docks)
        if lock { config.docksLocked = true }
        apply(config, controller: controller, select: docks.first?.id)
    }

    /// Entfernt alle Docks aus der Aufteilung – danach ist alles wie vorher
    static func removeSplit(controller: DockController) {
        let count = splitCount
        guard count > 0, confirm("Aufteilung zurücksetzen?",
                                 "Die \(count) Docks aus der Aufteilung werden entfernt, auch wenn du sie angepasst hast. Selbst angelegte Docks und dein macOS-Dock bleiben, wie sie sind.",
                                 button: "Zurücksetzen") else { return }
        var config = DockStore.shared.config
        config.docks.removeAll(where: \.fromSplit)
        apply(config, controller: controller, select: nil)
    }

    /// Alle Einstellungen auf Anfang: keine Docks, Standard-Design und -Module.
    /// Textbausteine und Verlauf bleiben.
    static func resetAll(controller: DockController) {
        guard confirm("Alle Einstellungen zurücksetzen?",
                      "Alle Docks werden entfernt, Design, Kürzel und Module gehen auf Anfang. Textbausteine, Makros und Verlauf der Zwischenablage bleiben erhalten.",
                      button: "Zurücksetzen") else { return }
        var config = DockStore.freshConfig()
        config.loginItemOffered = DockStore.shared.config.loginItemOffered
        config.setupDone = true
        config.macros = DockStore.shared.config.macros
        apply(config, controller: controller, select: nil)
    }

    // MARK: Hilfsfunktionen

    private static func apply(_ config: AppConfig, controller: DockController, select: UUID? = nil) {
        DockStore.shared.config = config
        DockStore.shared.save()
        controller.sync(forcePosition: true)
        SettingsSelection.shared.id = select ?? config.docks.first?.id ?? SettingsSelection.allDocks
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
