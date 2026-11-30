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
    /// `occupied`: Rahmen vorhandener Docks, die frei bleiben sollen.
    @MainActor static func suggestedDocks(style: DockStyle, avoiding occupied: [NSRect] = []) -> [DockConfig] {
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
            dock.fromSplit = true
            docks.append(dock)
        }
        return placeAsBars(docks, style: style, avoiding: occupied)
    }

    /// Verteilt Leisten reihum auf die Ränder links, rechts, oben, unten (senkrecht bzw. waagerecht) des
    /// Bildschirms unter der Maus – dort, wo man gerade die Einrichtung bedient. Je Rand stehen sie als Block
    /// mittig, vorhandene Docks (`occupied`) bleiben frei. Was am Rand keinen Platz mehr findet, kommt in eine
    /// Reihe weiter innen an die erste freie Stelle – die Symbole behalten ihre Größe und das gemeinsame Design.
    /// `screen` nur für Tests.
    @MainActor static func placeAsBars(_ input: [DockConfig], style: DockStyle, avoiding occupied: [NSRect] = [],
                            screen: NSRect? = nil) -> [DockConfig] {
        let vf = screen ?? NSScreen.visibleFrameUnderMouse
        let margin = 8.0, gap = 14.0
        var docks = input
        // Echte Größe je Dock und Ausrichtung (mit Titel, falls eingeblendet)
        let sizes = docks.map { d in
            (v: DockController.barSize(name: d.name, count: d.items.count, style: style, horizontal: false),
             h: DockController.barSize(name: d.name, count: d.items.count, style: style, horizontal: true))
        }
        func size(_ i: Int, _ e: BarEdge) -> NSSize { e.vertical ? sizes[i].v : sizes[i].h }
        func length(_ i: Int, _ e: BarEdge) -> Double { e.vertical ? size(i, e).height : size(i, e).width }
        let sideThick = sizes.map(\.v.width).max() ?? 0
        let rowThick = sizes.map(\.h.height).max() ?? 0

        /// Rahmen eines Docks in Reihe `lane` (0 = am Rand); `start` = Unterkante (senkrecht) bzw. linke Kante
        func frame(_ i: Int, _ e: BarEdge, lane: Int, start: Double) -> NSRect {
            let s = size(i, e)
            let inset = margin + Double(lane) * ((e.vertical ? sideThick : rowThick) + gap)
            switch e {
            case .left:   return NSRect(x: vf.minX + inset, y: start, width: s.width, height: s.height)
            case .right:  return NSRect(x: vf.maxX - inset - s.width, y: start, width: s.width, height: s.height)
            case .top:    return NSRect(x: start, y: vf.maxY - inset - s.height, width: s.width, height: s.height)
            case .bottom: return NSRect(x: start, y: vf.minY + inset, width: s.width, height: s.height)
            }
        }
        var blocked = occupied.map { $0.insetBy(dx: -gap, dy: -gap) }
        func put(_ i: Int, _ e: BarEdge, _ r: NSRect) {
            docks[i].orientation = e.vertical ? .vertical : .horizontal
            docks[i].originX = r.minX
            docks[i].originY = r.maxY
            blocked.append(r.insetBy(dx: -gap, dy: -gap))
        }

        // 1. Freie Abschnitte am Rand. Waagerechte Leisten lassen die Ecken für die senkrechten frei,
        //    vorhandene Docks schneiden Lücken heraus.
        var slots: [BarSlot] = []
        for e in BarEdge.allCases {
            let (lo, hi) = e.vertical
                ? (vf.minY + margin, vf.maxY - margin)
                : (vf.minX + margin + sideThick + gap, vf.maxX - margin - sideThick - gap)
            let thick = e.vertical ? sideThick : rowThick
            let band: NSRect
            switch e {
            case .left:   band = NSRect(x: vf.minX + margin, y: lo, width: thick, height: hi - lo)
            case .right:  band = NSRect(x: vf.maxX - margin - thick, y: lo, width: thick, height: hi - lo)
            case .top:    band = NSRect(x: lo, y: vf.maxY - margin - thick, width: hi - lo, height: thick)
            case .bottom: band = NSRect(x: lo, y: vf.minY + margin, width: hi - lo, height: thick)
            }
            let cuts = blocked.filter { $0.intersects(band) }
                .map { e.vertical ? ($0.minY, $0.maxY) : ($0.minX, $0.maxX) }
                .sorted { $0.0 < $1.0 }
            var start = lo
            for (a, b) in cuts {
                if min(a, hi) > start { slots.append(BarSlot(edge: e, lo: start, hi: min(a, hi))) }
                start = max(start, b)
            }
            if hi > start { slots.append(BarSlot(edge: e, lo: start, hi: hi)) }
        }

        // 2. Reihum auf die Ränder verteilen, je Rand in den Abschnitt mit dem meisten Platz
        var leftover: [Int] = []
        for i in docks.indices {
            let choice = (0..<4).lazy.compactMap { k -> Int? in
                let e = BarEdge.allCases[(i + k) % 4]
                return slots.indices
                    .filter { slots[$0].edge == e && slots[$0].need(length(i, e), gap: gap) <= slots[$0].room }
                    .max { slots[$0].free < slots[$1].free }
            }.first
            guard let s = choice else { leftover.append(i); continue }
            slots[s].used = slots[s].need(length(i, slots[s].edge), gap: gap)
            slots[s].members.append(i)
        }

        // 3. Je Abschnitt als Block mittig: senkrecht von oben nach unten, waagerecht von links nach rechts
        for slot in slots where !slot.members.isEmpty {
            let mid = (slot.lo + slot.hi) / 2
            var cursor = slot.edge.vertical ? mid + slot.used / 2 : mid - slot.used / 2
            for i in slot.members {
                let len = length(i, slot.edge)
                put(i, slot.edge, frame(i, slot.edge, lane: 0, start: slot.edge.vertical ? cursor - len : cursor))
                cursor += slot.edge.vertical ? -(len + gap) : len + gap
            }
        }

        // 4. Kein Platz mehr am Rand: weiter innen die erste freie Stelle, von der Mitte aus gesucht
        let area = vf.insetBy(dx: margin - 0.5, dy: margin - 0.5)
        for i in leftover {
            var spot: (BarEdge, NSRect)?
            search: for lane in 1...12 {
                for k in 0..<4 {
                    let e = BarEdge.allCases[(i + k) % 4]
                    let len = length(i, e)
                    let (lo, hi) = e.vertical ? (vf.minY + margin, vf.maxY - margin) : (vf.minX + margin, vf.maxX - margin)
                    guard hi - lo >= len else { continue }
                    let mid = (lo + hi - len) / 2
                    for step in 0...Int((hi - lo) / 8) {
                        let start = mid + Double((step + 1) / 2) * 8 * (step % 2 == 0 ? 1 : -1)
                        guard start >= lo, start + len <= hi else { continue }
                        let r = frame(i, e, lane: lane, start: start)
                        if area.contains(r), !blocked.contains(where: { $0.intersects(r) }) {
                            spot = (e, r)
                            break search
                        }
                    }
                }
            }
            if let (e, r) = spot {
                put(i, e, r)
            } else {
                // Bildschirm randvoll: ganz sichtbar in der Mitte (überdeckt dann etwas – nur bei sehr vielen Apps
                // auf sehr kleinem Bildschirm). Waagerecht, wenn es so passt, sonst senkrecht.
                let e: BarEdge = length(i, .top) <= vf.width - margin * 2 ? .top : .left
                let s = size(i, e)
                put(i, e, NSRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height))
            }
        }
        return docks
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

/// Bildschirmrand für Leisten beim Aufteilen
enum BarEdge: CaseIterable {
    case left, right, top, bottom
    var vertical: Bool { self == .left || self == .right }
}

/// Freier Abschnitt an einem Rand und die Leisten, die dort als Block stehen
struct BarSlot {
    let edge: BarEdge
    let lo: Double, hi: Double
    var used = 0.0
    var members: [Int] = []
    var room: Double { hi - lo }
    var free: Double { room - used }
    func need(_ length: Double, gap: Double) -> Double { used + (members.isEmpty ? 0 : gap) + length }
}
