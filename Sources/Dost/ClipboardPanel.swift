import AppKit
import SwiftUI

// MARK: - Fenster (wird Tastaturfenster, ohne die vorherige App zu deaktivieren)

final class ClipboardPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 920, height: 520),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .modalPanel
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Spalten und Zeilen

/// Drei Spalten: links angeheftet, Mitte Texte, rechts Bilder
enum ClipColumn: Int, CaseIterable {
    case pinned, texts, images
}

struct ClipRow: Identifiable, Equatable {
    let item: ClipItem
    let shortcut: String?       // „⌘1“ … „⌘0“
    var id: UUID { item.id }
}

@MainActor
final class ClipPanelModel: ObservableObject {
    let store: ClipboardStore
    @Published var query = "" { didSet { if oldValue != query { selections = [0, 0, 0]; rebuild() } } }
    @Published var page = 0
    @Published var column: ClipColumn = .texts
    @Published var selections: [Int] = [0, 0, 0]
    @Published private(set) var pinnedRows: [ClipRow] = []
    @Published private(set) var textRows: [ClipRow] = []
    @Published private(set) var imageRows: [ClipRow] = []
    @Published var accessibilityMissing = false

    static let pageSize = 10

    init(store: ClipboardStore) {
        self.store = store
    }

    /// Auswahl in der aktiven Spalte
    var selection: Int {
        get { selections[column.rawValue] }
        set { selections[column.rawValue] = newValue }
    }

    func rows(_ c: ClipColumn) -> [ClipRow] {
        switch c {
        case .pinned: return pinnedRows
        case .texts: return textRows
        case .images: return imageRows
        }
    }

    var pageCount: Int { max(1, Int(ceil(Double(store.pinned.count) / Double(Self.pageSize)))) }

    var pinnedTitle: String {
        pageCount > 1 && query.isEmpty ? "Angeheftet · \(page + 1)/\(pageCount)" : "Angeheftet"
    }

    func rebuild() {
        page = min(page, pageCount - 1)
        let q = query.trimmingCharacters(in: .whitespaces)
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func matches(_ item: ClipItem) -> Bool {
            if q.isEmpty { return true }
            if q.hasPrefix("#") { return !item.abbreviation.isEmpty && item.abbreviation.hasPrefix(q.lowercased()) }
            let hay = item.kind == .image ? "bild \(item.imageSize ?? "") \(item.sourceApp ?? "")" : item.text
            return hay.range(of: q, options: opts) != nil
                || item.title.range(of: q, options: opts) != nil
                || item.abbreviation.range(of: q, options: opts) != nil
        }

        if q.isEmpty {
            let start = page * Self.pageSize
            pinnedRows = store.pinned.dropFirst(start).prefix(Self.pageSize).enumerated().map { n, item in
                ClipRow(item: item, shortcut: "⌘\((n + 1) % 10)")
            }
        } else {
            pinnedRows = store.pinned.filter(matches).map { ClipRow(item: $0, shortcut: nil) }
        }
        textRows = store.history.filter { $0.kind == .text && matches($0) }.prefix(300).map { ClipRow(item: $0, shortcut: nil) }
        imageRows = store.history.filter { $0.kind == .image && matches($0) }.prefix(100).map { ClipRow(item: $0, shortcut: nil) }
        for c in ClipColumn.allCases {
            selections[c.rawValue] = min(selections[c.rawValue], max(0, rows(c).count - 1))
        }
        // Bei einer Suche dorthin springen, wo es Treffer gibt
        if rows(column).isEmpty, let first = ClipColumn.allCases.first(where: { !rows($0).isEmpty }) {
            column = first
        }
    }

    var selectedItem: ClipItem? {
        let r = rows(column)
        return r.indices.contains(selection) ? r[selection].item : nil
    }

    func move(_ delta: Int) {
        let count = rows(column).count
        guard count > 0 else { NSSound.beep(); return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    /// ← → oder Tab: Spalte wechseln (leere Spalten werden übersprungen)
    func switchColumn(_ delta: Int) {
        var c = column.rawValue
        for _ in 0..<ClipColumn.allCases.count {
            c = (c + delta + 3) % 3
            if let next = ClipColumn(rawValue: c), !rows(next).isEmpty {
                column = next
                return
            }
        }
        NSSound.beep()
    }

    func turnPage(_ delta: Int) {
        let newPage = min(max(page + delta, 0), pageCount - 1)
        guard newPage != page else { NSSound.beep(); return }
        page = newPage
        selections[ClipColumn.pinned.rawValue] = 0
        rebuild()
    }

    /// ⌘1 … ⌘0 → Eintrag auf der aktuellen Seite
    func pinnedItem(slot: Int) -> ClipItem? {
        let index = page * Self.pageSize + slot
        return store.pinned.indices.contains(index) ? store.pinned[index] : nil
    }

    /// Beim Öffnen: in der Mitte beginnen, sonst wo etwas ist
    func resetFocus() {
        selections = [0, 0, 0]
        column = .texts
        if textRows.isEmpty, let first = ClipColumn.allCases.first(where: { !rows($0).isEmpty }) { column = first }
    }
}

// MARK: - Ansicht

struct ClipListView: View {
    @ObservedObject var model: ClipPanelModel
    let onActivate: @MainActor (ClipItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                column(.pinned, title: model.pinnedTitle, symbol: "pin", empty: "Noch nichts angeheftet.\n⌘P heftet einen Eintrag an.")
                    .frame(width: 250)
                Divider().opacity(0.5)
                column(.texts, title: "Texte", symbol: "text.alignleft", empty: model.query.isEmpty ? "Noch nichts kopiert." : "Keine Treffer.")
                    .frame(maxWidth: .infinity)
                Divider().opacity(0.5)
                column(.images, title: "Bilder", symbol: "photo", empty: model.query.isEmpty ? "Keine Bilder." : "Keine Treffer.")
                    .frame(width: 250)
            }
            Divider().opacity(0.5)
            footer
        }
    }

    private func column(_ c: ClipColumn, title: String, symbol: String, empty: String) -> some View {
        let rows = model.rows(c)
        let focused = model.column == c
        let sel = model.selections[c.rawValue]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title.uppercased())
                Spacer()
                if !rows.isEmpty { Text("\(rows.count)").foregroundStyle(.tertiary) }
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(focused ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
            if rows.isEmpty {
                Spacer()
                Text(empty)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                ClipRowView(row: row, column: c, selected: focused && index == sel,
                                            marked: !focused && index == sel, store: model.store)
                                    .id(row.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { onActivate(row.item) }
                                    .onTapGesture {
                                        model.column = c
                                        model.selections[c.rawValue] = index
                                    }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .onChange(of: model.selections[c.rawValue]) { newValue in
                        guard rows.indices.contains(newValue) else { return }
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(rows[newValue].id) }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if model.accessibilityMissing {
                Label("Nur kopieren – für direktes Einfügen „Bedienungshilfen“ erlauben", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text("↑↓ wählen")
                Text("← → Spalte")
                Text("↩ einfügen")
                Text("⌘1–0 angeheftet")
                Text("⌘P anheften")
                Text("⌘⌫ löschen")
                Text("#kürzel")
            }
            Spacer()
            Text("esc").foregroundStyle(.tertiary)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}

struct ClipRowView: View {
    let row: ClipRow
    let column: ClipColumn
    let selected: Bool          // Auswahl in der aktiven Spalte
    let marked: Bool            // Auswahl in einer anderen Spalte (dezent)
    let store: ClipboardStore

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.unitsStyle = .short
        return f
    }()

    private var meta: String {
        var parts: [String] = []
        if row.item.kind == .image, let size = row.item.imageSize { parts.append(size) }
        if let app = row.item.sourceApp { parts.append(app) }
        parts.append(Self.relative.localizedString(for: row.item.date, relativeTo: Date()))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if row.item.kind == .image {
                imageRow
            } else {
                textRow
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.accentColor : (marked ? Color.primary.opacity(0.08) : Color.clear))
        )
    }

    private var primary: Color { selected ? .white : .primary }
    private var secondary: Color { selected ? Color.white.opacity(0.75) : .secondary }

    private var textRow: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.item.title.isEmpty ? row.item.preview : row.item.title)
                    .lineLimit(column == .texts ? 2 : 1)
                    .foregroundStyle(primary)
                Text(column == .pinned && !row.item.title.isEmpty
                     ? row.item.text.replacingOccurrences(of: "\n", with: " ⏎ ")
                     : meta)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .foregroundStyle(secondary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                if let shortcut = row.shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(secondary)
                }
                if !row.item.abbreviation.isEmpty {
                    Text(row.item.abbreviation)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(selected ? 0.25 : 0.08)))
                        .foregroundStyle(secondary)
                }
                if column != .pinned, store.isPinned(row.item.id) {
                    Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(secondary)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var imageRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image = store.image(for: row.item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
            }
            HStack {
                Text(meta).font(.system(size: 10.5)).lineLimit(1).foregroundStyle(secondary)
                Spacer()
                if let shortcut = row.shortcut {
                    Text(shortcut).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(secondary)
                }
            }
        }
        .padding(6)
    }
}
