import AppKit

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

    // MARK: macOS-Dock aufteilen

    /// Docks aus den Apps im echten macOS-Dock, sortiert nach Themen (nur auf Wunsch, nie automatisch).
    /// Das macOS-Dock selbst bleibt unverändert – die Docks sind eine Kopie.
    /// Jede Gruppe wird eine sichtbare Leiste am Bildschirmrand – wie das gewohnte Dock, damit Neue
    /// gleich sehen, was passiert ist. Knopf, Kreis oder „an der Maus“ wählt man danach selbst.
    /// Ist das macOS-Dock leer oder nicht lesbar, dienen bekannte Apple-Apps als Grundlage.
    static func suggestedDocks(style: DockStyle = DockStyle()) -> [DockConfig] {
        var apps = macDockApps()
        if apps.count < 4 {
            let all = allApps()
            let fallback = ["Safari", "Mail", "Nachrichten", "Messages", "Kalender", "Calendar", "Notizen", "Notes",
                            "Erinnerungen", "Reminders", "Fotos", "Photos", "Musik", "Music", "Systemeinstellungen",
                            "System Settings", "App Store", "Aktivitätsanzeige", "Activity Monitor", "Terminal"]
            for name in fallback {
                if let url = find(name, in: all), !apps.contains(url) { apps.append(url) }
            }
        }
        var groups: [AppGroup: [URL]] = [:]
        for app in apps { groups[AppGroup.of(app), default: []].append(app) }
        // Gruppen mit nur einer App landen unter „Privat & Weitere“ – keine Ein-App-Docks
        for group in AppGroup.allCases where group != .other && groups[group]?.count == 1 {
            groups[.other, default: []].append(contentsOf: groups.removeValue(forKey: group) ?? [])
        }

        var docks: [DockConfig] = []
        for group in AppGroup.allCases {
            guard let urls = groups[group], !urls.isEmpty else { continue }
            var dock = DockConfig(name: group.title, items: urls.prefix(12).map { DockItem(path: $0.path) })
            dock.kind = .bar
            dock.visible = true
            dock.fromSplit = true
            docks.append(dock)
        }
        return fitAsBars(docks, style: style)
    }

    /// Legt die Leisten an die Ränder. Passen nicht alle (sehr volles macOS-Dock, kleiner Bildschirm),
    /// bekommen die neuen Docks schrittweise kleinere Symbole – nur sie, das gemeinsame Design bleibt.
    static func fitAsBars(_ docks: [DockConfig], style: DockStyle, screen: NSRect? = nil) -> [DockConfig] {
        let sizes = [style.iconSize] + [40, 32, 26, 22].filter { $0 < style.iconSize }
        for size in sizes {
            var small = style
            small.iconSize = size
            var trial = docks
            let fits = placeAsBars(&trial, style: small, screen: screen)
            guard fits || size == sizes.last else { continue }
            if size != style.iconSize {
                for i in trial.indices { trial[i].useGlobalStyle = false; trial[i].style = small }
            }
            return trial
        }
        return docks
    }

    /// Verteilt Leisten reihum auf die Ränder links, rechts, oben, unten (senkrecht bzw. waagerecht)
    /// und mittet sie dort, ohne dass sie sich überlappen. Passt eine Leiste nirgends mehr ganz hin,
    /// kommt sie an den Rand mit dem meisten Platz.
    /// Ergebnis: true, wenn alle Leisten ganz an die Ränder gepasst haben.
    @discardableResult
    static func placeAsBars(_ docks: inout [DockConfig], style: DockStyle,
                            screen: NSRect? = nil) -> Bool {
        enum Edge: CaseIterable { case left, right, top, bottom }
        let vf = screen ?? (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin = 8.0, gap = 14.0
        let thick = style.iconSize + Double(IconView.dotSpace) + style.padding * 2
        func length(_ n: Int) -> Double {
            Double(n) * style.iconSize + Double(max(n - 1, 0)) * style.spacing + style.padding * 2
        }
        func vertical(_ e: Edge) -> Bool { e == .left || e == .right }
        // Waagerechte Leisten lassen die Ecken frei, dort liegen die senkrechten
        func room(_ e: Edge) -> Double {
            vertical(e) ? vf.height - margin * 2 : vf.width - (margin + thick + gap) * 2
        }

        var used: [Edge: Double] = [:]
        var placed: [Edge: [Int]] = [:]
        var allFit = true
        for i in docks.indices {
            let len = length(docks[i].items.count)
            func need(_ e: Edge) -> Double { (used[e] ?? 0) + (placed[e] == nil ? 0 : gap) + len }
            let order = Edge.allCases.indices.map { Edge.allCases[(i + $0) % Edge.allCases.count] }
            let fitting = order.first { need($0) <= room($0) }
            if fitting == nil { allFit = false }
            let edge = fitting ?? Edge.allCases.max { room($0) - (used[$0] ?? 0) < room($1) - (used[$1] ?? 0) }!
            used[edge] = need(edge)
            placed[edge, default: []].append(i)
        }

        for (edge, list) in placed {
            let total = used[edge] ?? 0
            // Laufposition entlang des Randes: senkrecht von oben nach unten, waagerecht von links nach rechts
            var cursor = vertical(edge) ? vf.midY + total / 2 : vf.midX - total / 2
            for i in list {
                let len = length(docks[i].items.count)
                docks[i].orientation = vertical(edge) ? .vertical : .horizontal
                switch edge {
                case .left:   docks[i].originX = vf.minX + margin;          docks[i].originY = cursor
                case .right:  docks[i].originX = vf.maxX - margin - thick;  docks[i].originY = cursor
                case .top:    docks[i].originX = cursor;                    docks[i].originY = vf.maxY - margin
                case .bottom: docks[i].originX = cursor;                    docks[i].originY = vf.minY + margin + thick
                }
                cursor += vertical(edge) ? -(len + gap) : (len + gap)
            }
        }
        return allFit
    }

    /// Apps, die im macOS-Dock angeheftet sind (com.apple.dock → persistent-apps)
    static func macDockApps() -> [URL] {
        guard let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]]
        else { return [] }
        var seen = Set<String>()
        return tiles.compactMap { tile in
            guard let data = tile["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let string = file["_CFURLString"] as? String else { return nil }
            let url = string.hasPrefix("file://") ? URL(string: string) : URL(fileURLWithPath: string)
            guard let url, url.pathExtension == "app",
                  FileManager.default.fileExists(atPath: url.path),
                  seen.insert(url.standardizedFileURL.path).inserted else { return nil }
            return url.standardizedFileURL
        }
    }
}

/// Themen für die Vorschläge. Reihenfolge = Reihenfolge der Docks (und der Kürzel ⌃⌥1, ⌃⌥2 …).
enum AppGroup: CaseIterable {
    case browser, communication, work, ai, media, system, other

    var title: String {
        switch self {
        case .browser: return "Browser"
        case .communication: return "Kommunikation"
        case .work: return "Arbeit"
        case .ai: return "KI"
        case .media: return "Medien & Kreatives"
        case .system: return "System & Werkzeuge"
        case .other: return "Privat & Weitere"
        }
    }

    private static let rules: [(AppGroup, [String])] = [
        (.browser, ["safari", "chrome", "firefox", "edgemac", "microsoft edge", "arc", "thebrowser", "brave",
                    "opera", "vivaldi", "orion", "duckduckgo", "zen browser"]),
        (.ai, ["chatgpt", "claude", "gemini", "perplexity", "copilot", "le chat", "ollama", "lm studio"]),
        (.communication, ["com.apple.mail", "mail", "gmail", "messages", "nachrichten", "facetime", "slack", "teams",
                          "zoom", "discord", "whatsapp", "telegram", "signal", "outlook", "spark", "front", "skype",
                          "threema", "webex", "kontakte", "contacts"]),
        (.system, ["systemeinstellungen", "system settings", "systempreferences", "app store", "apps", "terminal",
                   "iterm", "aktivitätsanzeige", "activity monitor", "festplattendienstprogramm", "disk utility",
                   "passwörter", "passwords", "1password", "bitwarden", "filezilla", "finder", "launchpad", "rechner",
                   "calculator", "vorschau", "preview", "time machine", "nimble", "dost"]),
        (.media, ["fotos", "photos", "musik", "music", "spotify", "podcasts", "tv", "figma", "pixelmator", "affinity",
                  "final cut", "imovie", "garageband", "logic", "photoshop", "lightroom", "capcut", "davinci", "vlc", "youtube", "netflix", "prime video"]),
        (.work, ["notizen", "notes", "kalender", "calendar", "erinnerungen", "reminders", "pages", "numbers",
                 "keynote", "word", "excel", "powerpoint", "notion", "obsidian", "xcode", "visual studio code",
                 "cursor", "freeform", "todoist", "things", "fantastical", "docs", "dokumente", "sheets", "tabellen",
                 "präsentationen", "slides", "google drive", "dropbox", "onedrive", "pcloud", "zed", "sublime", "bbedit"])
    ]

    static func of(_ app: URL) -> AppGroup {
        let bundle = Bundle(url: app)
        let id = (bundle?.bundleIdentifier ?? "").lowercased()
        let name = app.deletingPathExtension().lastPathComponent.lowercased()
        let category = (bundle?.infoDictionary?["LSApplicationCategoryType"] as? String ?? "").lowercased()

        // Lange Stichwörter dürfen irgendwo im Namen stehen, kurze (bis 4 Zeichen) nur als ganzes Wort
        func nameMatches(_ t: String) -> Bool {
            if t.contains(".") { return false }
            if t.count > 4 { return name.contains(t) }
            return name == t || name.hasPrefix(t + " ") || name.hasPrefix(t + ".") || name.hasSuffix(" " + t)
        }
        func idMatches(_ t: String) -> Bool {
            if t.contains(".") { return id == t }
            return t.count > 4 ? id.contains(t) : id.hasSuffix("." + t)
        }

        // 1. Name der App
        for (group, list) in rules where list.contains(where: nameMatches) { return group }
        // 2. Kennung – aber nicht bei Web-Apps aus Chrome & Co. (z. B. Gmail), die tragen die Browser-Kennung
        let webApp = id.contains(".app.") || app.path.contains("/Chrome Apps") || id.contains("webapp")
        if !webApp {
            for (group, list) in rules where list.contains(where: idMatches) { return group }
        }
        // 3. Kategorie, die die App selbst angibt
        if category.contains("social-networking") { return .communication }
        if category.contains("utilities") || category.contains("developer-tools") { return .system }
        if ["photography", "graphics-design", "video", "music", "entertainment"].contains(where: category.contains) { return .media }
        if ["productivity", "business", "finance", "education", "reference"].contains(where: category.contains) { return .work }
        return .other
    }
}
