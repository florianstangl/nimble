import AppKit

/// Absturzbericht: macOS legt nach jedem Absturz unter ~/Library/Logs/DiagnosticReports eine `.ips`-Datei an.
/// Beim nächsten Start fasst Nimble die neueste davon zusammen – nur Technik (Version, macOS, Mac-Modell,
/// Art des Absturzes, Programmstellen), keine Pfade, Namen oder Inhalte – und fragt, ob sie gemeldet werden soll.
/// Gesendet wird nie von selbst: „Auf GitHub melden“ öffnet ein vorausgefülltes Issue im Browser,
/// „Kopieren“ legt den Text in die Zwischenablage (für das Kontaktformular).
enum CrashReport {
    struct Report: Equatable {
        let date: Date
        let version: String
        let text: String

        var title: String { "Absturz in Nimble \(version)" }

        /// Neues GitHub-Issue mit Titel und Bericht (die Adresse darf nicht beliebig lang werden)
        @MainActor
        var issueURL: URL {
            var c = URLComponents(string: "https://github.com/\(UpdateCheck.repo)/issues/new")!
            let intro = "Nimble ist abgestürzt. Was habe ich gerade gemacht?\n\n(bitte kurz beschreiben)\n\n"
            var body = intro + "```\n" + text + "\n```"
            if body.count > 6000 { body = intro + "```\n" + String(text.prefix(5800)) + "\n…\n```" }
            c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
            return c.url!
        }
    }

    static var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
    static let bundleID = "de.florian.nimble"
    /// Datum des zuletzt angebotenen Berichts – jeder Absturz wird nur einmal angeboten
    private static let seenKey = "crashReportSeen"

    /// Neuester Absturzbericht von Nimble (höchstens `maxAge` alt)
    static func latest(maxAge: TimeInterval = 14 * 86_400, now: Date = Date()) -> Report? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return nil }
        let candidates = files
            .filter { $0.lastPathComponent.hasPrefix("Nimble") && $0.pathExtension == "ips" }
            .compactMap { url -> (URL, Date)? in
                guard let date = try? url.resourceValues(forKeys: Set(keys)).contentModificationDate,
                      now.timeIntervalSince(date) < maxAge else { return nil }
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
        for (url, date) in candidates.prefix(5) {
            if let text = try? String(contentsOf: url, encoding: .utf8), let report = parse(text, date: date) { return report }
        }
        return nil
    }

    /// Bericht, der noch nicht angeboten wurde
    static func unseen() -> Report? {
        guard let report = latest() else { return nil }
        let seen = UserDefaults.standard.double(forKey: seenKey)
        return report.date.timeIntervalSince1970 > seen + 0.5 ? report : nil
    }

    static func markSeen(_ report: Report) {
        UserDefaults.standard.set(report.date.timeIntervalSince1970, forKey: seenKey)
    }

    // MARK: Zusammenfassen

    /// `.ips` = eine Zeile JSON-Kopf + JSON-Inhalt. Nur ausgewählte, technische Felder werden übernommen.
    static func parse(_ ips: String, date: Date) -> Report? {
        guard let newline = ips.firstIndex(of: "\n"),
              let head = json(ips[..<newline]), (head["bundleID"] as? String) == bundleID,
              let body = json(ips[ips.index(after: newline)...]) else { return nil }
        let version = head["app_version"] as? String ?? "?"
        var lines: [String] = []
        lines.append("Nimble \(version) (\(head["build_version"] as? String ?? "?")) · \(head["os_version"] as? String ?? "macOS ?")"
                     + " · \(body["modelCode"] as? String ?? "Mac") · \(body["cpuType"] as? String ?? "")")
        if let time = head["timestamp"] as? String { lines.append("Zeit: \(time.prefix(16))") }

        let exception = body["exception"] as? [String: Any]
        var kind = [exception?["type"] as? String, exception?["signal"] as? String].compactMap { $0 }.joined(separator: " / ")
        if let indicator = (body["termination"] as? [String: Any])?["indicator"] as? String { kind += " – \(indicator)" }
        lines.append("Art: \(kind.isEmpty ? "?" : kind)")
        if let reason = body["exceptionReason"] as? [String: Any] {
            let name = reason["name"] as? String ?? ""
            let message = reason["composed_message"] as? String ?? ""
            lines.append("Ausnahme: \(name) \(message)".trimmingCharacters(in: .whitespaces))
        }
        if let asi = body["asi"] as? [String: [String]] {
            for (lib, notes) in asi.sorted(by: { $0.key < $1.key }) { lines.append("Hinweis (\(lib)): \(notes.joined(separator: "; "))") }
        }

        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "?" }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = body["faultingThread"] as? Int ?? threads.firstIndex { $0["triggered"] as? Bool == true } ?? 0

        func frames(_ list: [[String: Any]]?, onlyNimble: Bool, limit: Int) -> [String] {
            (list ?? []).compactMap { frame -> String? in
                let index = frame["imageIndex"] as? Int ?? -1
                let image = images.indices.contains(index) ? images[index] : "?"
                if onlyNimble && (image != "Nimble" || isEntry(frame["symbol"] as? String)) { return nil }
                if let symbol = frame["symbol"] as? String { return "\(image)  \(symbol)" }
                return "\(image)  +0x\(String(frame["imageOffset"] as? Int ?? 0, radix: 16))"
            }
            .prefix(limit).map { "  " + $0 }
        }
        func label(_ i: Int, _ t: [String: Any]) -> String {
            let name = [t["name"] as? String, t["queue"] as? String].compactMap { $0 }.joined(separator: ", ")
            return "Thread \(i)" + (name.isEmpty ? "" : " (\(name))")
        }

        if let backtrace = body["lastExceptionBacktrace"] as? [[String: Any]], !backtrace.isEmpty {
            lines.append("")
            lines.append("Ausnahme ausgelöst bei:")
            lines += frames(backtrace, onlyNimble: false, limit: 16)
        }
        if threads.indices.contains(faulting) {
            lines.append("")
            lines.append("Abgestürzt: \(label(faulting, threads[faulting]))")
            lines += frames(threads[faulting]["frames"] as? [[String: Any]], onlyNimble: false, limit: 24)
        }
        // Was Nimble gleichzeitig anderswo tat – oft die eigentliche Ursache (z. B. zwei Threads an einer Sache)
        var others = 0
        for (i, t) in threads.enumerated() where i != faulting && others < 6 {
            let own = frames(t["frames"] as? [[String: Any]], onlyNimble: true, limit: 6)
            guard !own.isEmpty else { continue }
            others += 1
            lines.append("")
            lines.append("Zugleich in \(label(i, t)):")
            lines += own
        }
        return Report(date: date, version: version, text: anonymized(lines.joined(separator: "\n")))
    }

    /// Programmstart – steht unten in jedem Hauptthread und sagt nichts über den Absturz
    private static func isEntry(_ symbol: String?) -> Bool {
        guard let symbol else { return false }
        return symbol == "main" || symbol.contains("NimbleMain") || symbol.contains("withExtendedLifetime")
    }

    /// Sicherheitshalber: Benutzerordner aus allen Texten entfernen (z. B. in Fehlermeldungen von macOS)
    static func anonymized(_ text: String) -> String {
        text.replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
    }

    private static func json(_ s: Substring) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
    }

    // MARK: Anzeigen

    /// Beim Start: gab es seit dem letzten Mal einen Absturz, kurz danach fragen
    @MainActor
    static func offerAtLaunch() {
        DispatchQueue.global(qos: .utility).async {
            guard let report = unseen() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    markSeen(report)
                    show(report, afterCrash: true)
                }
            }
        }
    }

    /// Aus der Anleitung: letzten Bericht zeigen, auch wenn er schon angeboten wurde
    @MainActor
    static func showLatest() {
        if let report = latest() {
            show(report, afterCrash: false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Kein Absturz gefunden"
        alert.informativeText = "In den letzten 14 Tagen ist Nimble nicht abgestürzt."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @MainActor @discardableResult
    static func show(_ report: Report, afterCrash: Bool) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = afterCrash ? "Nimble ist beim letzten Mal abgestürzt" : "Letzter Absturzbericht"
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        alert.informativeText = """
            Absturz am \(formatter.string(from: report.date)). Hilfst du, den Fehler zu finden? \
            Der Bericht unten enthält nur technische Angaben – keine Dateien, Namen oder Inhalte. \
            Gesendet wird nichts von selbst.
            """
        // Text ohne Umbruch, waagerecht und senkrecht scrollbar, beginnt oben
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isSelectable = false   // sonst wird es aktives Feld, und NSAlert rollt den Text in die Mitte („Kopieren“ reicht)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.minSize = scroll.contentSize
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        text.string = report.text
        text.sizeToFit()
        scroll.documentView = text
        let holder = NSView(frame: scroll.frame)
        holder.addSubview(scroll)
        alert.accessoryView = holder
        alert.addButton(withTitle: "Auf GitHub melden")
        alert.addButton(withTitle: "Kopieren")
        alert.addButton(withTitle: afterCrash ? "Nicht melden" : "Schließen")
        alert.buttons[0].toolTip = "Öffnet im Browser ein neues Issue mit diesem Bericht – du siehst alles, bevor du es abschickst."
        alert.buttons[1].toolTip = "Legt den Bericht in die Zwischenablage, z. B. für das Kontaktformular auf leben-offroad.de."
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(report.issueURL)
        case .alertSecondButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report.title + "\n\n" + report.text, forType: .string)
        default:
            break
        }
        return response
    }
}
