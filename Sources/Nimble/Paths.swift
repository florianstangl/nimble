import Foundation
import AppKit

/// Wo Nimble seine Daten ablegt: ~/Library/Application Support/Nimble
/// Beim ersten Start werden Docks, Einstellungen, Zwischenablage und Pins aus „Dost“ (früherer Name)
/// bzw. dem noch älteren „Andock“-Ordner übernommen. Die alten Ordner bleiben unverändert.
enum AppPaths {
    static let support: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let own = base.appendingPathComponent("Nimble", isDirectory: true)
        if !fm.fileExists(atPath: own.path), let old = Migration.oldFolder {
            try? fm.copyItem(at: old, to: own)
            Migration.didCopy = true
        }
        try? fm.createDirectory(at: own, withIntermediateDirectories: true)
        onlyOwner(own)
        return own
    }()

    /// Ordner nur für das eigene Benutzerkonto lesbar (700) – auch für schon vorhandene Ordner.
    /// Der Zwischenablage-Verlauf kann persönliche Texte enthalten.
    private static func onlyOwner(_ folder: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    static func file(_ name: String) -> URL {
        support.appendingPathComponent(name)
    }

    /// Eigene Symbole für Links in Docks
    static let icons: URL = {
        let url = support.appendingPathComponent("icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Ordner für Bilder aus der Zwischenablage
    static let clips: URL = {
        let url = support.appendingPathComponent("clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        onlyOwner(url)
        return url
    }()
}

/// Umzug von „Dost“ (so hieß Nimble bis 0.43)
@MainActor
enum Migration {
    static let oldBundleID = "de.florian.dost"
    static let oldApp = URL(fileURLWithPath: "/Applications/Dost.app")
    /// true, wenn bei diesem Start Daten aus Dost übernommen wurden
    nonisolated(unsafe) static var didCopy = false

    nonisolated static var oldFolder: URL? {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ["Dost", "Andock"].map { base.appendingPathComponent($0, isDirectory: true) }
            .first { fm.fileExists(atPath: $0.path) }
    }

    static var needed: Bool {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return !FileManager.default.fileExists(atPath: base.appendingPathComponent("Nimble").path) && oldFolder != nil
    }

    /// Vor dem ersten Laden: laufendes Dost beenden (es schreibt beim Beenden noch einmal seine Daten),
    /// danach Fenstergrößen & Co. aus Dosts Voreinstellungen übernehmen.
    static func prepare() {
        guard needed else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID)
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(4)
        while others.contains(where: { !$0.isTerminated }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        if let old = UserDefaults.standard.persistentDomain(forName: oldBundleID) {
            for (key, value) in old where UserDefaults.standard.object(forKey: key) == nil {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
    }

    static var oldAppInstalled: Bool { FileManager.default.fileExists(atPath: oldApp.path) }

    /// Alte App beenden und in den Papierkorb legen (lässt sich von dort zurückholen)
    @discardableResult
    static func trashOldApp() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID).forEach { $0.forceTerminate() }
        return (try? FileManager.default.trashItem(at: oldApp, resultingItemURL: nil)) != nil
    }
}
