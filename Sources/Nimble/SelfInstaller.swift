import AppKit

/// Läuft ganz am Anfang jedes Starts, bevor Docks, Kürzel oder Autostart angefasst werden.
///
/// Nimble ist nicht bei Apple beglaubigt. Beim ersten Start (nach „Dennoch öffnen“) startet macOS die App
/// deshalb aus einem versteckten Schattenordner („App Translocation“). Dort kann Nimble sich nicht
/// zuverlässig als Autostart-App eintragen – sehr wahrscheinlich die Ursache für das frühere Hängen.
///
/// Der SelfInstaller sorgt deshalb dafür, dass Nimble immer aus /Applications läuft:
/// - Liegt Nimble in „Programme“, steht aber noch unter Quarantäne → Vermerk entfernen, von dort neu starten.
/// - Läuft Nimble aus der DMG oder den Downloads → anbieten, sich in „Programme“ zu installieren,
///   und dabei eine ältere Version ersetzen (so wird jede neue DMG zum Update).
@MainActor
enum SelfInstaller {
    static let target = URL(fileURLWithPath: "/Applications/Nimble.app")

    /// `true` = normal weiterstarten. `false` = Nimble startet gleich neu oder beendet sich.
    static func checkAtLaunch() -> Bool {
        let running = Bundle.main.bundleURL.standardizedFileURL
        let translocated = running.path.contains("/AppTranslocation/")
        let original = (translocated ? originalURL(of: running) : running) ?? running

        if original.standardizedFileURL.path == target.path {
            guard translocated || hasQuarantine(target) else { return true }
            Updater.removeQuarantine(target)
            if translocated {
                Updater.relaunch(target)
                return false
            }
            return true
        }

        // Selbst gebaute Fassungen (build.sh legt sie nach /Applications, Entwicklung in .build) nicht stören
        if running.path.contains("/.build/") || running.path.contains("/build/Nimble.app") { return true }

        return offerInstall(from: running)
    }

    /// Wird nur aufgerufen, wenn Nimble aus /Applications läuft (Autostart zeigt sonst ins Leere)
    static var runsFromApplications: Bool {
        Bundle.main.bundleURL.standardizedFileURL.path == target.path
    }

    // MARK: Installieren aus der DMG / den Downloads

    private static func offerInstall(from running: URL) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let newVersion = Updater.currentVersion
        let newBuild = Int(Updater.currentBuild) ?? 0
        let installedInfo = NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        let installedVersion = installedInfo?["CFBundleShortVersionString"] as? String
        let installedBuild = Int(installedInfo?["CFBundleVersion"] as? String ?? "") ?? 0

        // Gleiche oder neuere Version ist schon installiert → einfach die installierte öffnen
        if installedInfo != nil && installedBuild >= newBuild {
            NSWorkspace.shared.open(target)
            NSApp.terminate(nil)
            return false
        }

        let alert = NSAlert()
        if let installedVersion {
            alert.messageText = "Nimble auf \(newVersion) aktualisieren?"
            alert.informativeText = "Installiert ist Version \(installedVersion). Deine Docks, Textbausteine und Einstellungen bleiben erhalten."
            alert.addButton(withTitle: "Aktualisieren")
        } else {
            alert.messageText = "Nimble in „Programme“ installieren?"
            alert.informativeText = "Nimble läuft gerade direkt aus der heruntergeladenen Datei. Damit es bei jedem Anmelden startet und sich später aktualisieren lässt, gehört es in den Ordner „Programme“."
            alert.addButton(withTitle: "Installieren")
        }
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else {
            NSApp.terminate(nil)
            return false
        }

        guard Updater.hasNimbleSignature(running) else {
            fail(Updater.signatureMessage)
            return false
        }
        quitOtherInstances()
        do {
            try Updater.replaceInstalled(target, with: running)
        } catch {
            fail(error.localizedDescription)
            return false
        }
        Updater.relaunch(target)
        return false
    }

    private static func fail(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Installation nicht möglich"
        alert.informativeText = text
        alert.runModal()
        NSApp.terminate(nil)
    }

    /// Eine ältere, laufende Nimble beenden, damit sie ersetzt werden kann
    private static func quitOtherInstances() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while others.contains(where: { !$0.isTerminated }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    // MARK: Hilfsfunktionen

    private static func hasQuarantine(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    /// Ursprünglicher Ort einer verschobenen („translozierten“) App, über Apples Security-Framework
    private static func originalURL(of url: URL) -> URL? {
        typealias Fn = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(handle, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        let fn = unsafeBitCast(symbol, to: Fn.self)
        return fn(url as CFURL, nil)?.takeRetainedValue() as URL?
    }
}
