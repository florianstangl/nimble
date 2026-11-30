import SwiftUI
import AppKit

/// „Was ist neu“: liest `Changelog.json` aus dem App-Bundle (offline, neueste Version oben).
/// Dieselbe Datei liefert im Workflow die Release-Notizen auf GitHub.
struct ChangelogEntry: Decodable, Identifiable {
    struct Item: Decodable, Hashable {
        let type: String   // "neu", "besser" oder "behoben"
        let text: String
    }
    let version: String
    let date: String       // "JJJJ-MM"
    let summary: String?
    let items: [Item]
    var id: String { version }

    static func load() -> [ChangelogEntry] {
        guard let url = Bundle.main.url(forResource: "Changelog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([ChangelogEntry].self, from: data) else { return [] }
        return list.sorted { UpdateCheck.isNewer($0.version, than: $1.version) }
    }

    /// "2026-12" → "Dezember 2026"
    var dateText: String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 2, (1...12).contains(parts[1]) else { return date }
        let months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli",
                      "August", "September", "Oktober", "November", "Dezember"]
        return "\(months[parts[1] - 1]) \(parts[0])"
    }
}

struct WhatsNewView: View {
    let close: () -> Void
    private let entries = ChangelogEntry.load()

    var body: some View {
        VStack(spacing: 0) {
            Text("Was ist neu")
                .font(.headline)
                .padding(.top, 16)
                .padding(.bottom, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if entries.isEmpty {
                        Text("Keine Angaben in dieser Version.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Version \(entry.version)").font(.callout.weight(.semibold))
                                if entry.version == Updater.currentVersion {
                                    Text("installiert").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(entry.dateText).font(.caption).foregroundStyle(.secondary)
                            }
                            if let summary = entry.summary {
                                Text(summary).font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(entry.items, id: \.self) { item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(Self.label(item.type))
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Self.color(item.type))
                                        .frame(width: 62, alignment: .leading)
                                    Text(item.text)
                                        .font(.callout)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            HStack {
                Link("Alle Versionen auf GitHub", destination: UpdateCheck.releasesPage)
                    .font(.caption)
                Spacer()
                Button("Fertig", action: close)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 440, height: 420)
    }

    private static func label(_ type: String) -> String {
        switch type {
        case "neu": return "NEU"
        case "besser": return "VERBESSERT"
        case "behoben": return "BEHOBEN"
        default: return type.uppercased()
        }
    }

    private static func color(_ type: String) -> Color {
        switch type {
        case "neu": return .accentColor
        case "behoben": return .green
        default: return .secondary
        }
    }
}
