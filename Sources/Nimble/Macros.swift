import Foundation

// MARK: - Modul „Makros“: mehrere Schritte mit einem Tastenkürzel

/// Ein Schritt eines Makros. Bewusst ohne Skripte und ohne Return-Taste: Ein Makro bereitet vor,
/// abschicken muss man selbst.
struct MacroStep: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case checkClipboard, openLink, openApp, waitForApp, focusField, pause, typeText, pasteText, pressKey
        /// Schritt aus einer neueren Version – das Makro läuft dann nicht, statt ihn still zu überspringen
        case unknown
    }

    /// Tasten, die ein Makro drücken darf (kein ↩)
    enum Key: String, Codable, CaseIterable {
        case tab, escape, up, down, left, right, copy, selectAll

        var title: String {
            switch self {
            case .tab: "Tab ⇥"
            case .escape: "Esc"
            case .up: "Pfeil ↑"
            case .down: "Pfeil ↓"
            case .left: "Pfeil ←"
            case .right: "Pfeil →"
            case .copy: "Kopieren ⌘C"
            case .selectAll: "Alles auswählen ⌘A"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    /// Text, Link oder gesuchter Teil der Zwischenablage – je nach Art
    var text = ""
    var bundleID = ""
    var appName = ""
    var seconds = 1.0
    var key: Key = .tab

    init(_ kind: Kind, text: String = "", bundleID: String = "", appName: String = "", seconds: Double = 1, key: Key = .tab) {
        self.kind = kind
        self.text = text
        self.bundleID = bundleID
        self.appName = appName
        self.seconds = seconds
        self.key = key
    }

    enum CodingKeys: String, CodingKey { case id, kind, text, bundleID, appName, seconds, key }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .unknown
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? ""
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? 1
        if let raw = try c.decodeIfPresent(String.self, forKey: .key) {
            if let known = Key(rawValue: raw) { key = known } else { kind = .unknown }
        }
    }
}

/// Vorlage „Nachricht in Slack vorbereiten“: vier Angaben statt acht Schritten
struct SlackMessage: Codable, Equatable {
    static let bundleID = "com.tinyspeck.slackmacgap"

    var channelLink = ""
    var mention = ""
    var text = "Prüfe den Fall: \(MacroText.placeholder)"
    /// Nur starten, wenn die Zwischenablage das enthält (leer = egal)
    var mustContain = ""
    /// Zeit, die Slack zum Wechseln des Channels bekommt
    var wait = 1.5

    init() {}

    enum CodingKeys: String, CodingKey { case channelLink, mention, text, mustContain, wait }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = SlackMessage()
        channelLink = try c.decodeIfPresent(String.self, forKey: .channelLink) ?? d.channelLink
        mention = try c.decodeIfPresent(String.self, forKey: .mention) ?? d.mention
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? d.text
        mustContain = try c.decodeIfPresent(String.self, forKey: .mustContain) ?? d.mustContain
        wait = try c.decodeIfPresent(Double.self, forKey: .wait) ?? d.wait
    }

    enum Channel: Equatable {
        case ok(team: String, channel: String)
        /// „Link kopieren“ in Slack liefert nur den Channel, nicht den Workspace
        case teamMissing
        case empty, invalid
    }

    var channel: Channel { Self.parse(channelLink) }

    static func parse(_ raw: String) -> Channel {
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return .empty }
        guard let parts = URLComponents(string: link.contains("://") ? link : "https://" + link),
              let host = parts.host?.lowercased() else { return .invalid }
        func isTeam(_ s: String) -> Bool { s.range(of: "^[TE][A-Z0-9]{5,}$", options: .regularExpression) != nil }
        func isChannel(_ s: String) -> Bool { s.range(of: "^[CGD][A-Z0-9]{5,}$", options: .regularExpression) != nil }

        if parts.scheme?.lowercased() == "slack", host == "channel" {
            let items = parts.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, isChannel(id) else { return .invalid }
            guard let team = items.first(where: { $0.name == "team" })?.value, isTeam(team) else { return .teamMissing }
            return .ok(team: team, channel: id)
        }
        guard host == "slack.com" || host.hasSuffix(".slack.com") else { return .invalid }
        let path = parts.path.split(separator: "/").map(String.init)
        if path.count >= 3, path[0] == "client", isTeam(path[1]), isChannel(path[2]) {
            return .ok(team: path[1], channel: path[2])
        }
        if path.count >= 2, path[0] == "archives", isChannel(path[1]) { return .teamMissing }
        return .invalid
    }

    var steps: [MacroStep] {
        var list: [MacroStep] = []
        let must = mustContain.trimmingCharacters(in: .whitespaces)
        if !must.isEmpty || text.contains(MacroText.placeholder) { list.append(MacroStep(.checkClipboard, text: must)) }
        var link = ""
        if case let .ok(team, id) = channel { link = "slack://channel?team=\(team)&id=\(id)" }
        list.append(MacroStep(.openLink, text: link))
        list.append(MacroStep(.waitForApp, bundleID: Self.bundleID, appName: "Slack"))
        list.append(MacroStep(.pause, seconds: wait))
        list.append(MacroStep(.focusField))
        let name = mention.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            // Getippt statt eingefügt: Nur so schlägt Slack den Namen vor, Tab übernimmt ihn als echte Erwähnung
            list.append(MacroStep(.typeText, text: name.hasPrefix("@") ? name : "@" + name))
            list.append(MacroStep(.pause, seconds: 0.8))
            list.append(MacroStep(.pressKey, key: .tab))
            list.append(MacroStep(.pause, seconds: 0.3))
        }
        list.append(MacroStep(.pasteText, text: text))
        return list
    }
}

struct Macro: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var hotKey: HotKeyCombo?
    /// Gesetzt = aus der Slack-Vorlage, die Schritte entstehen aus den Angaben. „Schritte anpassen“ löst das auf.
    var slack: SlackMessage?
    var ownSteps: [MacroStep] = []

    var steps: [MacroStep] { slack?.steps ?? ownSteps }
    var displayName: String {
        let t = name.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Ohne Namen" : t
    }

    init(name: String, hotKey: HotKeyCombo? = nil, slack: SlackMessage? = nil, steps: [MacroStep] = []) {
        self.name = name
        self.hotKey = hotKey
        self.slack = slack
        self.ownSteps = steps
    }

    enum CodingKeys: String, CodingKey { case id, name, hotKey, slack, ownSteps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Makro"
        hotKey = try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey)
        slack = try c.decodeIfPresent(SlackMessage.self, forKey: .slack)
        ownSteps = try c.decodeIfPresent([MacroStep].self, forKey: .ownSteps) ?? []
    }

    /// Braucht die Freigabe „Bedienungshilfen“ (tippen, einfügen, Tasten)
    var needsAccessibility: Bool { steps.contains { [.typeText, .pasteText, .pressKey, .focusField].contains($0.kind) } }

    /// Was noch fehlt, bevor das Makro laufen kann
    var problem: String? {
        if let slack {
            switch slack.channel {
            case .empty: return "Es fehlt noch der Link zum Slack-Channel."
            case .teamMissing: return "Im Link fehlt der Workspace."
            case .invalid: return "Der Link zum Slack-Channel stimmt nicht."
            case .ok: break
            }
        }
        if steps.isEmpty { return "Das Makro hat noch keine Schritte." }
        for (i, step) in steps.enumerated() {
            let n = "Schritt \(i + 1)"
            switch step.kind {
            case .openLink where MacroText.link(step.text, clipboard: "https://example.com") == nil:
                return "\(n): Der Link fehlt oder ist nicht erlaubt."
            case .openApp where step.bundleID.isEmpty, .waitForApp where step.bundleID.isEmpty:
                return "\(n): Es ist noch keine App gewählt."
            case .typeText where step.text.isEmpty, .pasteText where step.text.isEmpty:
                return "\(n): Der Text ist leer."
            case .unknown:
                return "\(n) stammt aus einer neueren Nimble-Version."
            default: break
            }
        }
        return nil
    }
}

/// Platzhalter und Links
enum MacroText {
    static let placeholder = "{zwischenablage}"

    static func fill(_ text: String, clipboard: String) -> String {
        text.replacingOccurrences(of: placeholder, with: clipboard.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Zum Tippen: Zeilenumbrüche wären ein Druck auf ↩ und könnten etwas abschicken
    static func typed(_ text: String, clipboard: String) -> String {
        fill(text, clipboard: clipboard).components(separatedBy: .newlines)
            .joined(separator: " ").filter { !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
    }

    /// nil = kein gültiger oder kein erlaubter Link. Der Inhalt der Zwischenablage wird kodiert,
    /// er kann also weder Ziel noch Art des Links verändern. Dateien öffnen Makros nie (könnten Programme sein).
    static func link(_ raw: String, clipboard: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == placeholder {
            guard let url = URL(string: clip), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
            return url
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = clip.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        // Ohne Schema ist es eine Webadresse; „mailto:“ & Co. haben kein „//“
        let hasScheme = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9])", options: .regularExpression) != nil
        let full = (hasScheme ? text : "https://" + text).replacingOccurrences(of: placeholder, with: encoded)
        guard !text.isEmpty, let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              !["file", "javascript", "data"].contains(scheme) else { return nil }
        if scheme.hasPrefix("http"), (url.host ?? "").isEmpty { return nil }
        return url
    }
}

extension AppConfig {
    /// Makro ändern; seine Kacheln in den Docks übernehmen den Namen
    mutating func updateMacro(_ macro: Macro) {
        guard let i = macros.firstIndex(where: { $0.id == macro.id }) else { return }
        macros[i] = macro
        for d in docks.indices {
            for n in docks[d].items.indices where docks[d].items[n].macroID == macro.id && docks[d].items[n].title != macro.displayName {
                docks[d].items[n].title = macro.displayName
            }
        }
    }

    /// Makro samt seinen Kacheln entfernen
    mutating func removeMacro(_ id: UUID) {
        macros.removeAll { $0.id == id }
        for d in docks.indices where docks[d].items.contains(where: { $0.macroID == id }) {
            docks[d].items.removeAll { $0.macroID == id }
        }
    }

    func docksWithMacro(_ id: UUID) -> [DockConfig] { docks.filter { $0.items.contains { $0.macroID == id } } }

    /// Wem gehört diese Kombination schon? `excluding`: ID des App-Sprungs oder Makros, das sie gerade bekommt
    func hotKeyOwner(of combo: HotKeyCombo, excluding id: UUID) -> String? {
        func same(_ c: HotKeyCombo?) -> Bool { combo.sameKeys(as: c) }
        if let dock = docks.first(where: { same($0.hotKey) }) { return dock.name }
        if same(toggleAllHotKey) { return "Alle Docks ein/aus" }
        if same(clipboard.hotKey) { return "Zwischenablage" }
        if same(clipboard.screenshot.hotKey) { return "Bildschirmfoto" }
        if same(clipboard.shelf.hotKey) { return "Ablage für Dateien" }
        if modules.recorder && same(recorder.hotKey) { return "Bildschirmaufnahme" }
        if modules.mic && same(micHotKey) { return "Mikrofon-Menü" }
        if let jump = clipboard.appJumps.first(where: { $0.id != id && same($0.hotKey) }) { return jump.name }
        if modules.macros, let macro = macros.first(where: { $0.id != id && same($0.hotKey) }) { return macro.name }
        return nil
    }
}
