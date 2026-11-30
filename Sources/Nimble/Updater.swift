import AppKit
import Security
import UniformTypeIdentifiers

/// Update installieren: Datei (.dmg, .zip oder .app) → prüfen → ersetzen → neu starten.
/// Die Suche nach neuen Versionen bei GitHub steckt in `UpdateCheck`.
@MainActor
enum Updater {
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }
    /// Steht in der Fußzeile der Einstellungen hinter der (klickbaren) Versionsnummer
    static var creditLine: String {
        "Handgemacht, frei verschenkt · © \(String(copyrightYear)) Florian Stangl"
    }
    /// Jahr immer aktuell (Footer-Regel der Vibecoding-Projekte)
    static var copyrightYear: Int { Calendar.current.component(.year, from: Date()) }
    static let contactForm = URL(string: "https://kontakt.leben-offroad.de/kontakt.php")!
    static let website = URL(string: "https://leben-offroad.de")!

    /// Nur Apps mit dem Zertifikat „Nimble Signatur“ werden installiert. Der Hash gehört zu diesem
    /// selbst ausgestellten Zertifikat (Secrets der GitHub Actions). Wird das Zertifikat je ersetzt,
    /// muss dieser Wert mitgeändert werden – sonst lehnt der Updater jede neue Version ab.
    private static let requiredSignature =
        #"identifier "de.florian.nimble" and certificate root = H"1928a7bc77ccd2b098f69178b3f0de7eb4a3dd89""#

    static let signatureMessage = "Diese Datei ist nicht mit der Nimble-Signatur versehen. Sie stammt nicht aus einer offiziellen Nimble-Version oder wurde verändert.\n\nAus Sicherheitsgründen wird sie nicht installiert."

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }

    // MARK: Ablauf

    static func chooseAndInstall() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Nimble aktualisieren"
        panel.message = "Wähle die neue Datei „Nimble_vX.Y.dmg“ aus – meist liegt sie im Ordner „Downloads“."
        panel.prompt = "Installieren"
        panel.allowedContentTypes = [.diskImage, .zip, .applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(from: url)
    }

    /// `confirm: false`, wenn schon vorher gefragt wurde (Update von GitHub) – dann nur bei gleicher/älterer Version nachfragen
    static func install(from url: URL, confirm: Bool = true) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("NimbleUpdate-\(UUID().uuidString)")
        var mountPoint: URL?

        func cleanUp() {
            if let mountPoint { run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet", "-force"]) }
            try? fm.removeItem(at: work)
        }

        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)

            // 1. Neue App finden
            var sourceApp: URL?
            switch url.pathExtension.lowercased() {
            case "dmg":
                let mp = work.appendingPathComponent("mnt")
                try fm.createDirectory(at: mp, withIntermediateDirectories: true)
                guard run("/usr/bin/hdiutil", ["attach", url.path, "-nobrowse", "-readonly",
                                               "-noautoopen", "-mountpoint", mp.path]) == 0 else {
                    throw UpdateError.message("Die DMG-Datei ließ sich nicht öffnen.")
                }
                mountPoint = mp
                sourceApp = findApp(in: mp)
            case "zip":
                let unzipped = work.appendingPathComponent("zip")
                guard run("/usr/bin/ditto", ["-x", "-k", url.path, unzipped.path]) == 0 else {
                    throw UpdateError.message("Die ZIP-Datei ließ sich nicht entpacken.")
                }
                sourceApp = findApp(in: unzipped)
                if sourceApp == nil && containsSourceCode(unzipped) {
                    throw UpdateError.message("Diese ZIP enthält nur den Quellcode von Nimble, keine fertige App.\n\nWähle stattdessen die Datei „Nimble_vX.Y.dmg“.")
                }
            case "app":
                sourceApp = url
            default:
                break
            }

            guard let app = sourceApp else {
                throw UpdateError.message("In der Datei wurde keine Nimble-App gefunden.")
            }

            // 2. Prüfen, ob es wirklich Nimble ist
            guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
                throw UpdateError.message("Das ist keine Nimble-App.")
            }
            guard hasNimbleSignature(app) else {
                throw UpdateError.message(signatureMessage)
            }
            let newVersion = info["CFBundleShortVersionString"] as? String ?? "?"
            let newBuild = Int(info["CFBundleVersion"] as? String ?? "") ?? 0
            let oldBuild = Int(currentBuild) ?? 0

            // 3. Nachfragen
            if confirm || newBuild <= oldBuild {
                let alert = NSAlert()
                if newBuild > oldBuild {
                    alert.messageText = "Nimble \(newVersion) installieren?"
                } else if newBuild == oldBuild {
                    alert.messageText = "Version \(newVersion) ist bereits installiert. Trotzdem neu installieren?"
                } else {
                    alert.messageText = "Ältere Version \(newVersion) installieren?"
                }
                alert.informativeText = "Installiert: \(currentVersion)\nAusgewählt: \(newVersion)\n\nNimble startet danach automatisch neu. Deine Docks und Einstellungen bleiben erhalten."
                alert.addButton(withTitle: "Installieren")
                alert.addButton(withTitle: "Abbrechen")
                guard alert.runModal() == .alertFirstButtonReturn else {
                    cleanUp()
                    return
                }
            }

            // 4. Neben die laufende App kopieren und austauschen
            let target = Bundle.main.bundleURL
            try replaceInstalled(target, with: app)
            cleanUp()

            // 5. Neu starten
            relaunch(target)
        } catch {
            cleanUp()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Update nicht möglich"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: Gemeinsam mit dem SelfInstaller

    /// Kopiert `app` neben `target`, prüft die Kopie und ersetzt `target` (oder legt es neu an).
    static func replaceInstalled(_ target: URL, with app: URL) throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".Nimble-Update.app")
        try? fm.removeItem(at: staged)
        do {
            try fm.copyItem(at: app, to: staged)
        } catch {
            throw UpdateError.message("Keine Schreibrechte für „\(folder.path)“.\n\nZieh Nimble stattdessen selbst in den Ordner „Programme“.\n\n\(error.localizedDescription)")
        }
        // Kopie noch einmal prüfen, bevor die Quarantäne fällt und sie die installierte App ersetzt
        guard hasNimbleSignature(staged) else {
            try? fm.removeItem(at: staged)
            throw UpdateError.message(signatureMessage)
        }
        removeQuarantine(staged)   // keine Gatekeeper-Warnung beim Neustart
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: target)
        }
    }

    /// Entfernt den Vermerk „aus dem Internet geladen“ (nur an Nimble selbst)
    static func removeQuarantine(_ app: URL) {
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
    }

    // MARK: Hilfsfunktionen

    /// Prüft die Code-Signatur der App gegen das Nimble-Zertifikat (alle Dateien im Bundle müssen unverändert sein).
    static func hasNimbleSignature(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requiredSignature as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func findApp(in folder: URL) -> URL? {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: folder, includingPropertiesForKeys: nil,
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in en {
            if url.pathExtension == "app" {
                let plist = url.appendingPathComponent("Contents/Info.plist")
                if let info = NSDictionary(contentsOf: plist),
                   info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier {
                    return url
                }
                en.skipDescendants()
            } else if en.level > 3 {
                en.skipDescendants()
            }
        }
        return nil
    }

    private static func containsSourceCode(_ folder: URL) -> Bool {
        guard let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return false }
        for case let url as URL in en where url.lastPathComponent == "Package.swift" { return true }
        return false
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    static func relaunch(_ appURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", appURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
