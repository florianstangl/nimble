import AppKit
import SwiftUI

// MARK: - Fenster (wird Tastaturfenster, ohne die vorherige App zu deaktivieren)

final class ClipboardPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 480),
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

// MARK: - Zeilen für die Liste

enum ClipSection: String {
    case pinned, history, results
}

struct ClipRow: Identifiable, Equatable {
    let item: ClipItem
    let section: ClipSection
    let shortcut: String?       // „⌘1“ … „⌘0“
    var id: UUID { item.id }
}

@MainActor
final class ClipPanelModel: ObservableObject {
    let store: ClipboardStore
    @Published var query = "" { didSet { if oldValue != query { selection = 0; rebuild() } } }
    @Published var page = 0
    @Published var selection = 0
    @Published private(set) var rows: [ClipRow] = []
    @Published var accessibilityMissing = false

    static let pageSize = 10

    init(store: ClipboardStore) {
        self.store = store
    }

    var pageCount: Int { max(1, Int(ceil(Double(store.pinned.count) / Double(Self.pageSize)))) }

    var pinnedHeader: String {
        pageCount > 1 ? "Angeheftet  ·  Seite \(page + 1) von \(pageCount)   ⌘← ⌘→" : "Angeheftet"
    }

    func rebuild() {
        page = min(page, pageCount - 1)
        let q = query.trimmingCharacters(in: .whitespaces)
        var result: [ClipRow] = []
        if q.isEmpty {
            let start = page * Self.pageSize
            let slice = store.pinned.dropFirst(start).prefix(Self.pageSize)
            for (n, item) in slice.enumerated() {
                result.append(ClipRow(item: item, section: .pinned, shortcut: "⌘\((n + 1) % 10)"))
            }
            for item in store.history.prefix(150) {
                result.append(ClipRow(item: item, section: .history, shortcut: nil))
            }
        } else if q.hasPrefix("#") {
            let needle = q.lowercased()
            for item in store.abbreviated where item.abbreviation.hasPrefix(needle) {
                result.append(ClipRow(item: item, section: .results, shortcut: nil))
            }
        } else {
            let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            for item in store.pinned + store.history {
                let hay = item.kind == .image ? "bild \(item.imageSize ?? "") \(item.sourceApp ?? "")" : item.text
                if hay.range(of: q, options: opts) != nil
                    || item.title.range(of: q, options: opts) != nil
                    || item.abbreviation.range(of: q, options: opts) != nil {
                    result.append(ClipRow(item: item, section: .results, shortcut: nil))
                }
                if result.count >= 200 { break }
            }
        }
        rows = result
        selection = min(selection, max(0, rows.count - 1))
    }

    var selectedItem: ClipItem? {
        rows.indices.contains(selection) ? rows[selection].item : nil
    }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(selection + delta, 0), rows.count - 1)
    }

    func turnPage(_ delta: Int) {
        let newPage = min(max(page + delta, 0), pageCount - 1)
        guard newPage != page else { NSSound.beep(); return }
        page = newPage
        selection = 0
        rebuild()
    }

    /// ⌘1 … ⌘0 → Eintrag auf der aktuellen Seite
    func pinnedItem(slot: Int) -> ClipItem? {
        let index = page * Self.pageSize + slot
        return store.pinned.indices.contains(index) ? store.pinned[index] : nil
    }
}

// MARK: - Liste (SwiftUI)

struct ClipListView: View {
    @ObservedObject var model: ClipPanelModel
    let onActivate: @MainActor (ClipItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.rows.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "doc.on.clipboard").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(model.query.isEmpty ? "Noch nichts kopiert." : "Nichts gefunden.")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                                if index == 0 || model.rows[index - 1].section != row.section {
                                    header(for: row.section)
                                }
                                ClipRowView(row: row, selected: index == model.selection, store: model.store)
                                    .id(row.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { onActivate(row.item) }
                                    .onTapGesture { model.selection = index }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: model.selection) { newValue in
                        guard model.rows.indices.contains(newValue) else { return }
                        proxy.scrollTo(model.rows[newValue].id)
                    }
                }
            }
            Divider().opacity(0.5)
            footer
        }
    }

    @ViewBuilder
    private func header(for section: ClipSection) -> some View {
        let title: String = {
            switch section {
            case .pinned: return model.pinnedHeader
            case .history: return "Verlauf"
            case .results: return model.query.hasPrefix("#") ? "Kürzel" : "Treffer"
            }
        }()
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if model.accessibilityMissing {
                Label("Nur kopieren – für direktes Einfügen „Bedienungshilfen“ erlauben", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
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
    let selected: Bool
    let store: ClipboardStore

    var body: some View {
        HStack(spacing: 10) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                Text(row.item.preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                if !row.item.title.isEmpty && row.item.kind == .text {
                    Text(row.item.text.replacingOccurrences(of: "\n", with: " ⏎ "))
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                        .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary)
                }
            }
            Spacer(minLength: 6)
            if !row.item.abbreviation.isEmpty {
                Text(row.item.abbreviation)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(selected ? 0.25 : 0.08)))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
            }
            if row.section != .pinned, store.isPinned(row.item.id) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
            }
            if let shortcut = row.shortcut {
                Text(shortcut)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                    .frame(width: 28, alignment: .trailing)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, row.item.kind == .image ? 4 : 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
    }

    @ViewBuilder
    private var leading: some View {
        if row.item.kind == .image, let image = store.image(for: row.item) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 54, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
        } else {
            Image(systemName: row.section == .pinned ? "pin" : (row.item.abbreviation.isEmpty ? "text.alignleft" : "number"))
                .font(.system(size: 11))
                .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                .frame(width: 16)
        }
    }
}
