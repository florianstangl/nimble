import Foundation

/// Sucht beim ersten Start die Apps für die Start-Docks zusammen.
enum AppFinder {
    static var searchRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            home.appendingPathComponent("Applications")   // enthält auch "Chrome Apps" (z. B. Gmail)
        ]
    }

    static func allApps() -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for root in searchRoots {
            guard let en = fm.enumerator(at: root,
                                         includingPropertiesForKeys: nil,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in en {
                if url.pathExtension == "app" {
                    result.append(url)
                    en.skipDescendants()
                } else if en.level > 3 {
                    en.skipDescendants()
                }
            }
        }
        return result
    }

    static func find(_ name: String, in apps: [URL]) -> URL? {
        let wanted = name.lowercased()
        func appName(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        if let exact = apps.first(where: { appName($0) == wanted }) { return exact }
        return apps.first(where: { appName($0).hasPrefix(wanted) })
    }

    static func defaultDocks() -> [DockConfig] {
        let apps = allApps()
        let groups: [(String, [String])] = [
            ("Arbeit", ["Slack", "Front", "Google Chrome", "Gmail", "Figma"]),
            ("KI", ["Claude", "Gemini", "ChatGPT"]),
            ("Verwaltung", ["Recordly", "Purge", "FileZilla", "Wondershare"])
        ]
        return groups.map { group in
            var seen = Set<String>()
            let items = group.1
                .compactMap { find($0, in: apps) }
                .filter { seen.insert($0.path).inserted }
                .map { DockItem(path: $0.path) }
            return DockConfig(name: group.0, items: items)
        }
    }
}
