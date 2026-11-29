import AppKit
import Vision

// MARK: - Text-Aktionen (Rechtsklick auf einen Text in der Zwischenablage)

enum TextAction: String, CaseIterable, Identifiable {
    case joinLines, tidySpaces, upper, lower, capitalized, sentence, cleanLinks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .joinLines: return "Zeilenumbrüche entfernen"
        case .tidySpaces: return "Leerzeichen bereinigen"
        case .upper: return "GROSSBUCHSTABEN"
        case .lower: return "kleinbuchstaben"
        case .capitalized: return "Wörter Groß Beginnen"
        case .sentence: return "Satzanfang groß"
        case .cleanLinks: return "Tracking aus Links entfernen"
        }
    }

    func apply(_ raw: String) -> String {
        let de = Locale(identifier: "de_DE")
        // Zeilenumbrüche aus Apps und Webseiten vereinheitlichen (\r\n, \r, U+2028, U+2029, U+0085)
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n\n")
            .replacingOccurrences(of: "\u{0085}", with: "\n")
        switch self {
        case .joinLines:
            // Absätze (Leerzeile) bleiben, einzelne Umbrüche werden zu Leerzeichen
            let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n\n")
                .map { p -> String in
                    p.split(separator: "\n", omittingEmptySubsequences: true)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .joined(separator: " ")
                        // Silbentrennung am Zeilenende („Bei-\nspiel“) wieder zusammenziehen
                        .replacingOccurrences(of: #"(\p{L})- (\p{Ll})"#, with: "$1$2", options: .regularExpression)
                }
            return paragraphs.joined(separator: "\n\n")
        case .tidySpaces:
            return text.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in
                    line.replacingOccurrences(of: #"[ \t\u00A0\u2009\u202F]+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespaces)
                }
                .joined(separator: "\n")
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .upper:
            return text.uppercased(with: de)
        case .lower:
            return text.lowercased(with: de)
        case .capitalized:
            return text.capitalized(with: de)
        case .sentence:
            // Großbuchstabe am Textanfang, nach . ! ? und nach einer Leerzeile – einfache Umbrüche zählen nicht
            var result = ""
            var startOfSentence = true
            var previous: Character = " "
            for ch in text.lowercased(with: de) {
                if startOfSentence, ch.isLetter {
                    result += String(ch).uppercased(with: de)
                    startOfSentence = false
                } else {
                    result.append(ch)
                    if ".!?".contains(ch) || (ch == "\n" && previous == "\n") { startOfSentence = true }
                }
                previous = ch
            }
            return result
        case .cleanLinks:
            return Self.cleanLinks(in: text)
        }
    }

    /// Typische Werbe- und Tracking-Anhänge in Links (utm_, fbclid, gclid …)
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "igshid", "yclid",
        "_hsenc", "_hsmi", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "si", "ref_src", "spm",
    ]

    static func cleanLinks(in text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return text }
        var result = text
        let ns = text as NSString
        let matches = detector.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let original = ns.substring(with: match.range)
            guard var parts = URLComponents(string: original), let items = parts.queryItems, !items.isEmpty else { continue }
            let kept = items.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !trackingParameters.contains(name)
            }
            guard kept.count != items.count else { continue }
            parts.queryItems = kept.isEmpty ? nil : kept
            guard let cleaned = parts.string else { continue }
            result = (result as NSString).replacingCharacters(in: match.range, with: cleaned)
        }
        return result
    }
}

// MARK: - Text aus Bild erkennen (offline, Vision)

enum TextRecognizer {
    /// Erkennt Text in einem Bild (Deutsch und Englisch, genaue Erkennung). Läuft im Hintergrund.
    static func recognize(_ image: CGImage) async -> String {
        await Task.detached(priority: .userInitiated) { () -> String in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["de-DE", "en-US"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do { try handler.perform([request]) } catch { return "" }
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }

    static func recognize(fileAt url: URL) async -> String {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return "" }
        return await recognize(cg)
    }

    static func cgImage(_ image: NSImage) -> CGImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
