import Foundation

/// Wo Dost seine Daten ablegt: ~/Library/Application Support/Dost
/// Beim ersten Start werden Docks, Einstellungen und Statistik aus dem alten „Andock“-Ordner übernommen.
enum AppPaths {
    static let support: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dost = base.appendingPathComponent("Dost", isDirectory: true)
        let old = base.appendingPathComponent("Andock", isDirectory: true)
        if !fm.fileExists(atPath: dost.path) {
            if fm.fileExists(atPath: old.path) {
                try? fm.copyItem(at: old, to: dost)
            }
        }
        try? fm.createDirectory(at: dost, withIntermediateDirectories: true)
        return dost
    }()

    static func file(_ name: String) -> URL {
        support.appendingPathComponent(name)
    }

    /// Ordner für Bilder aus der Zwischenablage
    static let clips: URL = {
        let url = support.appendingPathComponent("clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}
