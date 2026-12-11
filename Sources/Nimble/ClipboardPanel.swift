import AppKit
import SwiftUI

// MARK: - Fenster (wird Tastaturfenster, ohne die vorherige App zu deaktivieren)

final class ClipboardPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 920, height: 520),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView, .resizable],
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

/// Liste im Fenster: Ziehen in der Liste soll Einträge sortieren und Spalten verbreitern,
/// nicht das ganze Fenster verschieben (das geht weiter am oberen Rand).
final class ClipHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Spalten und Zeilen

/// Drei Spalten: links die Pinnwand (angeheftet, in Seiten), Mitte Texte, rechts Bilder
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

    /// Textbaustein, der gerade bearbeitet wird (ersetzt Mitte und rechts durch den Editor)
    @Published var editingID: UUID?
    private(set) var editingIsNew = false
    /// Name der aktuellen Seite wird gerade geändert
    @Published var renamingPage = false
    /// Zeile unter der Maus (zeigt die kleinen Knöpfe)
    @Published var hoveredID: UUID?
    /// Eintrag, der gerade per Maus auf der Pinnwand verschoben wird
    var draggingID: UUID?

    /// Spaltenbreiten links und rechts (die Mitte nimmt den Rest), werden gemerkt
    @Published var leftWidth: CGFloat
    @Published var rightWidth: CGFloat
    private var resizeStart: CGFloat?

    /// Rückmeldungen an das Fenster (Eingabefelder in den Vordergrund holen)
    var onFocusField: ((String) -> Void)?
    var onFocusSearch: (() -> Void)?
    /// Fenster mit dem Griff unten rechts vergrößern (Verschiebung seit Beginn des Ziehens)
    var onResizeWindow: ((CGSize) -> Void)?
    var onEndResizeWindow: (() -> Void)?
    /// Fenster schließen (z. B. bevor ein Bild in „Vorschau“ geöffnet wird)
    var onCloseWindow: (() -> Void)?
    /// Zu einer App springen (aus dem Fenster: vorher schließen)
    var onJump: ((String) -> Void)?
    var onTextAction: ((ClipItem, TextAction) -> Void)?
    var onRecognizeText: ((ClipItem) -> Void)?
    var onEditImage: ((ClipItem) -> Void)?
    var onToShelf: ((ClipItem) -> Void)?
    /// Modul „Ablage“ an? Sonst fehlt „In die Ablage legen“
    @Published var shelfAvailable = true
    var onOpenSettings: (() -> Void)?
    /// Verlauf leeren nach Rückfrage: `true` = Bilder & Videos, `false` = Texte
    var onClearHistory: ((Bool) -> Void)?
    /// Kurze Rückmeldung unten im Fenster („Text kopiert“ …)
    @Published var notice: String?
    private var noticeTask: Task<Void, Never>?

    func flash(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// Neuester Text (oben in „Texte“) auswählen
    func selectNewestText() {
        rebuild()
        column = .texts
        selections[ClipColumn.texts.rawValue] = 0
    }
    /// App aus dem Programme-Ordner wählen
    var onChooseOtherApp: (() -> Void)?

    /// Bild, das gerade groß angezeigt wird
    @Published var previewID: UUID?
    /// App-Kürzel, das gerade aufgenommen wird
    @Published var recordingJumpID: UUID?
    @Published var jumpMessage: String?
    @Published var shortcutsWidth: CGFloat

    static let titlePlaceholder = "Titel (optional)"
    static let pageNamePlaceholder = "Name der Seite"
    static let minColumn: CGFloat = 180
    static let minMiddle: CGFloat = 220

    init(store: ClipboardStore) {
        self.store = store
        let d = UserDefaults.standard
        leftWidth = d.object(forKey: "clipLeftWidth") as? CGFloat ?? 260
        rightWidth = d.object(forKey: "clipRightWidth") as? CGFloat ?? 250
        shortcutsWidth = d.object(forKey: "clipShortcutsWidth") as? CGFloat ?? 230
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

    var pageCount: Int { max(1, store.pageCount) }

    var pinnedTitle: String {
        query.isEmpty ? store.pageName(page) : "Pinnwand · alle Seiten"
    }

    func rebuild() {
        page = min(max(page, 0), pageCount - 1)
        let q = query.trimmingCharacters(in: .whitespaces)
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func matches(_ item: ClipItem) -> Bool {
            if q.isEmpty { return true }
            if q.hasPrefix("#") { return !item.abbreviation.isEmpty && item.abbreviation.hasPrefix(q.lowercased()) }
            let hay: String
            switch item.kind {
            case .image: hay = "bild \(item.imageSize ?? "") \(item.sourceApp ?? "")"
            case .video: hay = "video aufnahme \(item.videoURL.lastPathComponent) \(item.imageSize ?? "")"
            case .text: hay = item.text
            }
            return hay.range(of: q, options: opts) != nil
                || item.title.range(of: q, options: opts) != nil
                || item.abbreviation.range(of: q, options: opts) != nil
        }

        if q.isEmpty {
            pinnedRows = store.items(onPage: page).enumerated().map { n, item in
                ClipRow(item: item, shortcut: n < ClipboardStore.slotsPerPage ? "⌘\((n + 1) % 10)" : nil)
            }
        } else {
            pinnedRows = store.pinned.filter { $0.page < pageCount && matches($0) }.map { ClipRow(item: $0, shortcut: nil) }
        }
        textRows = store.history.filter { $0.kind == .text && matches($0) }.prefix(300).map { ClipRow(item: $0, shortcut: nil) }
        imageRows = store.history.filter { $0.hasPicture && matches($0) }.prefix(100).map { ClipRow(item: $0, shortcut: nil) }
        for c in ClipColumn.allCases {
            selections[c.rawValue] = min(selections[c.rawValue], max(0, rows(c).count - 1))
        }
        // Bei einer Suche dorthin springen, wo es Treffer gibt
        if !q.isEmpty, rows(column).isEmpty, let first = ClipColumn.allCases.first(where: { !rows($0).isEmpty }) {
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
        if previewID != nil, column == .images { previewID = selectedItem?.id }
    }

    /// ← → oder Tab: Spalte wechseln (leere Spalten werden übersprungen, die Pinnwand nie)
    func switchColumn(_ delta: Int) {
        var c = column.rawValue
        for _ in 0..<ClipColumn.allCases.count {
            c = (c + delta + 3) % 3
            if let next = ClipColumn(rawValue: c), next == .pinned || !rows(next).isEmpty {
                column = next
                return
            }
        }
        NSSound.beep()
    }

    func turnPage(_ delta: Int) {
        let newPage = min(max(page + delta, 0), pageCount - 1)
        guard newPage != page else { NSSound.beep(); return }
        selectPage(newPage)
    }

    /// Seite der Pinnwand wählen (Reiter, Ziffernblock, ⌥1–9)
    func selectPage(_ p: Int) {
        guard p >= 0, p < pageCount else { NSSound.beep(); return }
        renamingPage = false
        if !query.isEmpty { query = ""; onFocusSearch?() }
        page = p
        selections[ClipColumn.pinned.rawValue] = 0
        column = .pinned
        rebuild()
    }

    /// ⌘1 … ⌘0 → Eintrag auf der aktuellen Seite
    func pinnedItem(slot: Int) -> ClipItem? {
        let items = store.items(onPage: page)
        return items.indices.contains(slot) ? items[slot] : nil
    }

    /// Beim Öffnen: in der Mitte beginnen, sonst wo etwas ist
    func resetFocus() {
        selections = [0, 0, 0]
        column = .texts
        if textRows.isEmpty, let first = ClipColumn.allCases.first(where: { !rows($0).isEmpty }) { column = first }
    }

    private func select(_ id: UUID) {
        if let i = pinnedRows.firstIndex(where: { $0.id == id }) {
            column = .pinned
            selections[ClipColumn.pinned.rawValue] = i
        }
    }

    // MARK: Pinnwand bearbeiten

    func togglePin(_ item: ClipItem) {
        if !store.togglePin(item.id, page: page) { NSSound.beep() }
        rebuild()
    }

    func newSnippet() {
        if !query.isEmpty { query = ""; onFocusSearch?() }
        guard let id = store.addSnippet(page: page) else { NSSound.beep(); return }
        if let p = store.pinned.first(where: { $0.id == id })?.page { page = p }
        rebuild()
        select(id)
        editingIsNew = true
        editingID = id
        onFocusField?(Self.titlePlaceholder)
    }

    /// Bearbeiten – ein Eintrag aus dem Verlauf wird dafür erst auf die aktuelle Seite geheftet
    func edit(_ item: ClipItem) {
        if !store.isPinned(item.id) {
            guard store.pin(item.id, page: page) else { NSSound.beep(); return }
            if let p = store.pinned.first(where: { $0.id == item.id })?.page { page = p }
            if !query.isEmpty { query = ""; onFocusSearch?() }
            rebuild()
        }
        select(item.id)
        editingIsNew = false
        editingID = item.id
        onFocusField?(Self.titlePlaceholder)
    }

    func closeEditor() {
        guard let id = editingID else { return }
        if editingIsNew, let item = store.item(id: id), item.kind == .text,
           item.title.isEmpty, item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.delete(id)     // leer gelassen → wieder weg
        }
        editingID = nil
        editingIsNew = false
        rebuild()
        onFocusSearch?()
    }

    func deleteEditing() {
        guard let id = editingID else { return }
        editingID = nil
        editingIsNew = false
        store.delete(id)
        rebuild()
        onFocusSearch?()
    }

    /// Kleines X: angeheftet → zurück in den Verlauf, sonst löschen
    func remove(_ item: ClipItem, in c: ClipColumn) {
        if editingID == item.id { editingID = nil; editingIsNew = false }
        if c == .pinned { store.unpin(item.id) } else { store.delete(item.id) }
        rebuild()
    }

    func startRenaming() {
        guard query.isEmpty else { return }
        renamingPage = true
        onFocusField?(Self.pageNamePlaceholder)
    }

    func endRenaming() {
        renamingPage = false
        onFocusSearch?()
    }

    /// ⌥↑ / ⌥↓: angehefteten Eintrag innerhalb der Seite verschieben
    func moveSelectedPinned(_ delta: Int) {
        guard column == .pinned, query.isEmpty, let item = selectedItem else { NSSound.beep(); return }
        store.movePinned(item.id, by: delta)
        rebuild()
        select(item.id)
    }

    func dragMove(_ id: UUID, onto target: UUID) {
        guard id != target else { return }
        store.movePinned(id, to: target)
        rebuild()
        select(id)
    }

    func dropOnPage(_ p: Int) {
        guard let id = draggingID else { return }
        draggingID = nil
        if store.moveToPage(id, page: p) {
            selectPage(p)
            select(id)
        } else {
            NSSound.beep()
        }
    }

    // MARK: Spaltenbreiten

    static let minShortcuts: CGFloat = 160

    func resizeLeft(by delta: CGFloat, total: CGFloat) {
        let start = resizeStart ?? leftWidth
        resizeStart = start
        leftWidth = min(max(start + delta, Self.minColumn), max(Self.minColumn, total - rightWidth - shortcutsWidth - Self.minMiddle))
    }

    func resizeRight(by delta: CGFloat, total: CGFloat) {
        let start = resizeStart ?? rightWidth
        resizeStart = start
        rightWidth = min(max(start - delta, Self.minColumn), max(Self.minColumn, total - leftWidth - shortcutsWidth - Self.minMiddle))
    }

    func resizeShortcuts(by delta: CGFloat, total: CGFloat) {
        let start = resizeStart ?? shortcutsWidth
        resizeStart = start
        shortcutsWidth = min(max(start - delta, Self.minShortcuts), max(Self.minShortcuts, total - leftWidth - rightWidth - Self.minMiddle))
    }

    func endResize() {
        resizeStart = nil
        UserDefaults.standard.set(Double(leftWidth), forKey: "clipLeftWidth")
        UserDefaults.standard.set(Double(rightWidth), forKey: "clipRightWidth")
        UserDefaults.standard.set(Double(shortcutsWidth), forKey: "clipShortcutsWidth")
    }

    // MARK: Bildvorschau

    func togglePreview() {
        if previewID != nil { previewID = nil; return }
        guard let item = selectedItem, item.hasPicture else { NSSound.beep(); return }
        previewID = item.id
    }

    func showPreview(_ item: ClipItem) {
        if let i = imageRows.firstIndex(where: { $0.id == item.id }) {
            column = .images
            selections[ClipColumn.images.rawValue] = i
        }
        previewID = item.id
    }

    func playVideo(_ item: ClipItem) {
        guard FileManager.default.fileExists(atPath: item.text) else { flash("Das Video ist nicht mehr da"); return }
        onCloseWindow?()
        NSWorkspace.shared.open(item.videoURL)
    }

    func revealVideo(_ item: ClipItem) {
        guard FileManager.default.fileExists(atPath: item.text) else { flash("Das Video ist nicht mehr da"); return }
        onCloseWindow?()
        NSWorkspace.shared.activateFileViewerSelecting([item.videoURL])
    }

    func editVideo(_ item: ClipItem) {
        guard FileManager.default.fileExists(atPath: item.text) else { flash("Das Video ist nicht mehr da"); return }
        onCloseWindow?()
        VideoEditorWindow.open(item.videoURL)
    }

    func openInPreviewApp(_ item: ClipItem) {
        guard let file = item.imageFile else { return }
        onCloseWindow?()
        NSWorkspace.shared.open(AppPaths.clips.appendingPathComponent(file))
    }

    // MARK: Zu App springen

    private var dockStore: DockStore { DockStore.shared }

    func addJump(bundleID: String, name: String) {
        if let existing = dockStore.config.clipboard.appJumps.first(where: { $0.bundleID == bundleID }) {
            startRecording(existing.id)
            return
        }
        let jump = AppJump(bundleID: bundleID, name: name)
        dockStore.config.clipboard.appJumps.append(jump)
        startRecording(jump.id)
    }

    func removeJump(_ id: UUID) {
        if recordingJumpID == id { stopRecording() }
        dockStore.config.clipboard.appJumps.removeAll { $0.id == id }
    }

    func startRecording(_ id: UUID) {
        recordingJumpID = id
        jumpMessage = "Kombination drücken: ⌃, ⌥ oder ⌘ plus eine Taste – oder eine Maustaste oder Touchpad-Geste – esc bricht ab"
        HotKeyManager.shared.suspended = true      // sonst fängt ein vorhandenes Kürzel die Taste ab
    }

    func stopRecording() {
        guard recordingJumpID != nil else { return }
        recordingJumpID = nil
        jumpMessage = nil
        HotKeyManager.shared.suspended = false
    }

    /// Aufgenommene Kombination übernehmen. false = schon vergeben (Aufnahme läuft weiter)
    @discardableResult
    func record(_ combo: HotKeyCombo) -> Bool {
        guard let id = recordingJumpID else { return false }
        if let owner = owner(of: combo, excluding: id) {
            jumpMessage = "\(combo.display) gehört schon zu „\(owner)“ – andere Kombination drücken"
            NSSound.beep()
            return false
        }
        if let i = dockStore.config.clipboard.appJumps.firstIndex(where: { $0.id == id }) {
            dockStore.config.clipboard.appJumps[i].hotKey = combo
        }
        stopRecording()
        return true
    }

    func clearJumpKey(_ id: UUID) {
        if let i = dockStore.config.clipboard.appJumps.firstIndex(where: { $0.id == id }) {
            dockStore.config.clipboard.appJumps[i].hotKey = nil
        }
    }

    /// Wem gehört diese Kombination schon (Docks, Zwischenablage, andere Apps)?
    func owner(of combo: HotKeyCombo, excluding id: UUID) -> String? {
        func same(_ c: HotKeyCombo?) -> Bool { combo.sameKeys(as: c) }
        let cfg = dockStore.config
        if let dock = cfg.docks.first(where: { same($0.hotKey) }) { return dock.name }
        if same(cfg.toggleAllHotKey) { return "Alle Docks ein/aus" }
        if same(cfg.clipboard.hotKey) { return "Zwischenablage" }
        if same(cfg.clipboard.screenshot.hotKey) { return "Bildschirmfoto" }
        if same(cfg.clipboard.shelf.hotKey) { return "Ablage für Dateien" }
        if let jump = cfg.clipboard.appJumps.first(where: { $0.id != id && same($0.hotKey) }) { return jump.name }
        return nil
    }
}

// MARK: - Schriftgröße

/// Faktor aus den Einstellungen („Schriftgröße“), gilt für alle Texte im Fenster und in der Kachel
private struct ClipFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var clipFontScale: CGFloat {
        get { self[ClipFontScaleKey.self] }
        set { self[ClipFontScaleKey.self] = newValue }
    }
}

private struct ClipFontModifier: ViewModifier {
    @Environment(\.clipFontScale) private var scale
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

extension View {
    /// Systemschrift in Punkten, mit der eingestellten Schriftgröße der Zwischenablage verrechnet
    func clipFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ClipFontModifier(size: size, weight: weight, design: design))
    }
}

/// Reicht die Schriftgröße aus den Einstellungen an das Fenster weiter
struct ClipFontScaled<Content: View>: View {
    @ObservedObject var dockStore: DockStore
    let content: Content

    var body: some View {
        content.environment(\.clipFontScale, CGFloat(dockStore.config.clipboard.fontScale))
    }
}

// MARK: - Ansicht

struct ClipListView: View {
    @ObservedObject var model: ClipPanelModel
    @ObservedObject var store: ClipboardStore
    let onActivate: @MainActor (ClipItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let total = geo.size.width
                let minC = ClipPanelModel.minColumn, minM = ClipPanelModel.minMiddle
                let short = min(model.shortcutsWidth, max(ClipPanelModel.minShortcuts, total - 2 * minC - minM))
                let left = min(model.leftWidth, max(minC, total - model.rightWidth - short - minM))
                let right = min(model.rightWidth, max(minC, total - left - short - minM))
                ZStack {
                    HStack(spacing: 0) {
                        pinnedColumn
                            .frame(width: left)
                        ColumnResizer(onChange: { model.resizeLeft(by: $0, total: total) }, onEnd: { model.endResize() })
                        if let id = model.editingID, store.pinned.contains(where: { $0.id == id }) {
                            ClipEditorView(model: model, store: store, id: id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            column(.texts, title: "Texte", symbol: "text.alignleft",
                                   empty: model.query.isEmpty ? "Noch nichts kopiert." : "Keine Treffer.")
                                .frame(maxWidth: .infinity)
                            ColumnResizer(onChange: { model.resizeRight(by: $0, total: total) }, onEnd: { model.endResize() })
                            column(.images, title: "Bilder & Videos", symbol: "photo.on.rectangle",
                                   empty: model.query.isEmpty ? "Keine Bilder oder Videos." : "Keine Treffer.")
                                .frame(width: right)
                        }
                        ColumnResizer(onChange: { model.resizeShortcuts(by: $0, total: total) }, onEnd: { model.endResize() })
                        ShortcutSheetView(model: model, dockStore: DockStore.shared, clips: store, inTile: false,
                                          onJump: { model.onJump?($0) })
                            .frame(width: short)
                    }
                    if let id = model.previewID { preview(id) }
                }
            }
            Divider().opacity(0.5)
            footer
        }
    }

    /// Bild groß über den Spalten; Klick, Leertaste oder esc schließt
    @ViewBuilder
    private func preview(_ id: UUID) -> some View {
        if let item = store.history.first(where: { $0.id == id }) ?? store.pinned.first(where: { $0.id == id }),
           let image = store.image(for: item) {
            ZStack {
                Rectangle().fill(Color.black.opacity(0.6))
                VStack(spacing: 8) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(radius: 12)
                    Text([item.imageSize, item.sourceApp].compactMap { $0 }.joined(separator: " · ")
                         + "   ·   Leertaste oder esc schließt")
                        .clipFont(11)
                        .foregroundStyle(Color.white.opacity(0.8))
                }
                .padding(18)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.previewID = nil }
            .transition(.opacity)
        }
    }

    // MARK: Pinnwand (links)

    private var pinnedColumn: some View {
        let focused = model.column == .pinned
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "pin")
                if model.renamingPage {
                    TextField(ClipPanelModel.pageNamePlaceholder, text: Binding(
                        get: { store.customPageName(model.page) },
                        set: { store.renamePage(model.page, to: $0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .clipFont(11)
                    .onSubmit { model.endRenaming() }
                } else {
                    Text(model.pinnedTitle.uppercased())
                        .lineLimit(1)
                        .help(model.query.isEmpty ? "Doppelklick: Seite umbenennen" : "")
                        .onTapGesture(count: 2) { model.startRenaming() }
                }
                Spacer(minLength: 4)
                Button { model.newSnippet() } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain)
                    .help("Neuer Textbaustein auf dieser Seite (⌘N)")
            }
            .clipFont(10, weight: .semibold)
            .foregroundStyle(focused ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 5)
            if model.query.isEmpty {
                pageTabs
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            list(.pinned, empty: model.query.isEmpty
                 ? "Diese Seite ist leer.\n＋ legt einen Textbaustein an,\n⌘P heftet einen Eintrag an."
                 : "Keine Treffer.")
        }
    }

    private var pageTabs: some View {
        HStack(spacing: 3) {
            ForEach(Array(0..<model.pageCount), id: \.self) { p in
                let current = p == model.page
                let filled = store.count(onPage: p) > 0
                Text("\(p + 1)")
                    .clipFont(10.5, weight: .semibold, design: .rounded)
                    .frame(maxWidth: .infinity, minHeight: 19)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(current ? Color.accentColor : Color.primary.opacity(filled ? 0.11 : 0.04)))
                    .foregroundStyle(current ? Color.white : (filled ? Color.primary : Color.secondary))
                    .contentShape(Rectangle())
                    .help(store.pageName(p) + (p < 9 ? "  (⌥\(p + 1))" : "  (⌥0)"))
                    .onTapGesture { model.selectPage(p) }
                    .onDrop(of: [.text], delegate: PageDropDelegate(page: p, model: model))
            }
        }
    }

    // MARK: Texte und Bilder

    private func column(_ c: ClipColumn, title: String, symbol: String, empty: String) -> some View {
        let rows = model.rows(c)
        let focused = model.column == c
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title.uppercased())
                Spacer()
                if !rows.isEmpty { Text("\(rows.count)").foregroundStyle(.tertiary) }
            }
            .clipFont(10, weight: .semibold)
            .foregroundStyle(focused ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
            list(c, empty: empty)
        }
    }

    @ViewBuilder
    private func list(_ c: ClipColumn, empty: String) -> some View {
        let rows = model.rows(c)
        let focused = model.column == c
        let sel = model.selections[c.rawValue]
        if rows.isEmpty {
            VStack {
                Spacer()
                Text(empty)
                    .clipFont(12)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
            .frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            // Im Verlauf: kräftige Überschrift, wenn ein neuer Tag beginnt
                            if c != .pinned, index == 0 || !Calendar.current.isDate(rows[index - 1].item.date, inSameDayAs: row.item.date) {
                                DayHeader(date: row.item.date, first: index == 0)
                            }
                            rowView(row, index: index, column: c, selected: focused && index == sel,
                                    marked: !focused && index == sel)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .onChange(of: model.selections[c.rawValue]) { newValue in
                    let current = model.rows(c)
                    guard current.indices.contains(newValue) else { return }
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(current[newValue].id) }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ClipRow, index: Int, column c: ClipColumn, selected: Bool, marked: Bool) -> some View {
        let base = ClipRowView(row: row, column: c, selected: selected, marked: marked,
                               hovered: model.hoveredID == row.id, model: model, store: store)
            .id(row.id)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { model.hoveredID = row.id } else if model.hoveredID == row.id { model.hoveredID = nil }
            }
            .onTapGesture(count: 2) { onActivate(row.item) }
            .onTapGesture {
                model.column = c
                model.selections[c.rawValue] = index
            }
            .contextMenu { rowMenu(row.item, column: c) }
        if row.item.kind == .video {
            // Video aus der Liste ziehen = Datei (z. B. in Mail, Chat oder Finder)
            base.onDrag { NSItemProvider(contentsOf: row.item.videoURL) ?? NSItemProvider() }
        } else if c == .pinned && model.query.isEmpty {
            base
                .onDrag {
                    model.draggingID = row.id
                    model.column = .pinned
                    model.selections[ClipColumn.pinned.rawValue] = index
                    return NSItemProvider(object: row.id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: PinDropDelegate(target: row.id, model: model))
        } else {
            base
        }
    }

    @ViewBuilder
    private func rowMenu(_ item: ClipItem, column c: ClipColumn) -> some View {
        if item.kind == .video {
            Button("Abspielen") { model.playVideo(item) }
            Button("Im Finder zeigen") { model.revealVideo(item) }
            Button("Bearbeiten …") { model.editVideo(item) }
            Divider()
        }
        if item.kind == .image {
            Button("Vorschau (Leertaste)") { model.showPreview(item) }
            Button("In „Vorschau“ öffnen") { model.openInPreviewApp(item) }
            Button("Bearbeiten …") { model.onEditImage?(item) }
            Divider()
            Button("Text erkennen und kopieren") { model.onRecognizeText?(item) }
            if model.shelfAvailable {
                Button("In die Ablage legen") { model.onToShelf?(item) }
            }
            Divider()
        }
        Button("Einfügen") { onActivate(item) }
        if item.kind == .text {
            Button("Bearbeiten …") { model.edit(item) }
            Menu("Text umwandeln") {
                ForEach(TextAction.allCases) { action in
                    Button(action.title) { model.onTextAction?(item, action) }
                }
            }
        }
        if item.kind != .video {
            Button(store.isPinned(item.id) ? "Von der Pinnwand nehmen" : "An die Pinnwand heften") {
                model.togglePin(item)
            }
        }
        Divider()
        Button("Entfernen") {
            if store.isPinned(item.id) { store.delete(item.id); model.rebuild() } else { model.remove(item, in: c) }
        }
        Divider()
        Button("Anleitung …") {
            model.onCloseWindow?()
            Guide.open("zwischenablage")
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let notice = model.notice {
                Label(notice, systemImage: "checkmark.circle")
                    .foregroundStyle(Color.accentColor)
            } else if model.accessibilityMissing {
                Label("Nur kopieren – für direktes Einfügen „Bedienungshilfen“ erlauben", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if model.editingID != nil {
                Text("Änderungen werden sofort gespeichert")
                Text("esc schließt den Editor")
            } else {
                Text("↑↓ wählen")
                Text("← → Spalte")
                Text("↩ einfügen")
                Text("⌘1–0 einfügen")
                Text("⌥1–9 Seite")
                Text("⌘N neu")
                Text("⌘E bearbeiten")
                Text("⌘P anheften")
                Text("⌥↑↓ sortieren")
            }
            Spacer()
            Text("esc").foregroundStyle(.tertiary)
            // Dezent: nur ein Papierkorb-Symbol, die Rückfrage kommt danach
            Menu {
                Button("Texte leeren …") { clear(pictures: false) }
                    .disabled(!store.history.contains { !$0.hasPicture })
                Button("Bilder & Videos leeren …") { clear(pictures: true) }
                    .disabled(!store.history.contains { $0.hasPicture })
            } label: {
                Image(systemName: "trash")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Verlauf leeren (Pinnwand bleibt)")
            Button { model.onOpenSettings?() } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help("Einstellungen der Zwischenablage")
            ResizeGrip(onChange: { model.onResizeWindow?($0) }, onEnd: { model.onEndResizeWindow?() })
        }
        .lineLimit(1)
        .clipFont(10.5)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    /// Rückfrage erst, wenn das Menü zu ist (sonst läuft der Dialog mitten im Menü-Ablauf)
    private func clear(pictures: Bool) {
        DispatchQueue.main.async { model.onClearHistory?(pictures) }
    }
}

/// Überschrift über den Einträgen eines Tages im Verlauf („Heute“, „Gestern“, „Montag, 1. Dezember“)
struct DayHeader: View {
    let date: Date
    let first: Bool

    private static let weekdayDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEEE, d. MMMM"
        return f
    }()
    private static let weekdayDateYear: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEEE, d. MMMM yyyy"
        return f
    }()

    static func title(for date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return "Heute" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "Gestern" }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return (sameYear ? weekdayDate : weekdayDateYear).string(from: date)
    }

    var body: some View {
        Text(Self.title(for: date))
            .clipFont(12, weight: .bold)
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.top, first ? 2 : 12)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Griff unten rechts: ziehen vergrößert oder verkleinert das Fenster
struct ResizeGrip: View {
    let onChange: @MainActor (CGSize) -> Void
    let onEnd: @MainActor () -> Void

    var body: some View {
        Path { p in
            for k in [4.0, 8.0, 12.0] {
                p.move(to: CGPoint(x: 13, y: 13 - k))
                p.addLine(to: CGPoint(x: 13 - k, y: 13))
            }
        }
        .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        .frame(width: 14, height: 14)
        .contentShape(Rectangle())
        .help("Ziehen: Fenster vergrößern")
        .onHover { inside in
            if #available(macOS 15.0, *) {
                if inside { NSCursor.frameResize(position: .bottomRight, directions: .all).push() } else { NSCursor.pop() }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { onChange($0.translation) }
                .onEnded { _ in onEnd() }
        )
    }
}

/// Schmaler Griff zwischen zwei Spalten: ziehen ändert die Breite
struct ColumnResizer: View {
    let onChange: @MainActor (CGFloat) -> Void
    let onEnd: @MainActor () -> Void

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { onChange($0.translation.width) }
                    .onEnded { _ in onEnd() }
            )
    }
}

/// Ziehen auf der Pinnwand: Der gezogene Eintrag rückt an den Platz, über dem die Maus ist
struct PinDropDelegate: DropDelegate {
    let target: UUID
    let model: ClipPanelModel

    func dropEntered(info: DropInfo) {
        MainActor.assumeIsolated {
            guard let id = model.draggingID, id != target else { return }
            withAnimation(.easeOut(duration: 0.15)) { model.dragMove(id, onto: target) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated { model.draggingID = nil }
        return true
    }
}

/// Eintrag auf einen Seiten-Reiter ziehen: wandert auf diese Seite
struct PageDropDelegate: DropDelegate {
    let page: Int
    let model: ClipPanelModel

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated { model.dropOnPage(page) }
        return true
    }
}

struct ClipRowView: View {
    let row: ClipRow
    let column: ClipColumn
    let selected: Bool          // Auswahl in der aktiven Spalte
    let marked: Bool            // Auswahl in einer anderen Spalte (dezent)
    let hovered: Bool
    let model: ClipPanelModel
    let store: ClipboardStore
    @Environment(\.clipFontScale) var scale

    /// Im Verlauf steht der Tag in der Überschrift, an der Zeile nur die Uhrzeit
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "HH:mm 'Uhr'"
        return f
    }()

    private var meta: String {
        var parts: [String] = []
        if row.item.kind == .video {
            parts.append(FileManager.default.fileExists(atPath: row.item.text) ? "Video" : "Video nicht mehr da")
            if let d = row.item.durationText { parts.append(d) }
        }
        if row.item.hasPicture, let size = row.item.imageSize { parts.append(size) }
        if let app = row.item.sourceApp { parts.append(app) }
        // Feste Pins ohne Zeitangabe – die Uhrzeit gehört nur zum laufenden Verlauf
        if column != .pinned { parts.append(Self.time.string(from: row.item.date)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if row.item.hasPicture {
                imageRow
            } else {
                textRow
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.accentColor : (marked ? Color.primary.opacity(0.08) : (hovered ? Color.primary.opacity(0.05) : Color.clear)))
        )
        .overlay(alignment: .topTrailing) {
            if hovered { actions.padding(4) }
        }
    }

    private var primary: Color { selected ? .white : .primary }
    private var secondary: Color { selected ? Color.white.opacity(0.75) : .secondary }

    /// Kleine Knöpfe beim Drüberfahren: bearbeiten, anheften, entfernen
    private var actions: some View {
        HStack(spacing: 2) {
            if row.item.kind == .text {
                smallButton("pencil", help: "Bearbeiten (⌘E)") { model.edit(row.item) }
            }
            if column != .pinned && row.item.kind != .video {
                smallButton(store.isPinned(row.item.id) ? "pin.slash" : "pin",
                            help: "An die Pinnwand heften (⌘P)") { model.togglePin(row.item) }
            }
            smallButton("xmark", help: column == .pinned ? "Von der Pinnwand nehmen (bleibt im Verlauf)" : "Entfernen") {
                model.remove(row.item, in: column)
            }
        }
        .padding(2)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
    }

    private func smallButton(_ symbol: String, help: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: { action() }) {
            Image(systemName: symbol)
                .clipFont(9.5, weight: .bold)
                .foregroundStyle(.secondary)
                .frame(width: 18 * scale, height: 18 * scale)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var textRow: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.item.title.isEmpty ? (row.item.text.isEmpty ? "Leerer Textbaustein" : row.item.preview) : row.item.title)
                    .lineLimit(column == .texts ? 2 : 1)
                    .foregroundStyle(primary)
                let sub = column == .pinned && !row.item.title.isEmpty
                    ? row.item.text.replacingOccurrences(of: "\n", with: " ⏎ ")
                    : meta
                if !sub.isEmpty {
                    Text(sub)
                        .clipFont(10.5)
                        .lineLimit(1)
                        .foregroundStyle(secondary)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                if let shortcut = row.shortcut {
                    Text(shortcut)
                        .clipFont(11, weight: .medium, design: .rounded)
                        .foregroundStyle(secondary)
                }
                if !row.item.abbreviation.isEmpty {
                    Text(row.item.abbreviation)
                        .clipFont(10, weight: .medium, design: .monospaced)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(selected ? 0.25 : 0.08)))
                        .foregroundStyle(secondary)
                }
                if column != .pinned, store.isPinned(row.item.id) {
                    Image(systemName: "pin.fill").clipFont(9).foregroundStyle(secondary)
                }
            }
            .opacity(hovered ? 0 : 1)
        }
        .clipFont(13)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var imageRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image = store.thumbnail(for: row.item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .overlay {
                        if row.item.kind == .video {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 26))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.45))
                                .shadow(radius: 3)
                        }
                    }
            }
            HStack {
                Text(meta).clipFont(10.5).lineLimit(1).foregroundStyle(secondary)
                Spacer()
                if let shortcut = row.shortcut {
                    Text(shortcut).clipFont(11, weight: .medium, design: .rounded).foregroundStyle(secondary)
                }
            }
        }
        .padding(6)
    }
}

// MARK: - Textbaustein bearbeiten (im Fenster, statt Mitte und rechts)

struct ClipEditorView: View {
    @ObservedObject var model: ClipPanelModel
    @ObservedObject var store: ClipboardStore
    let id: UUID

    private var item: ClipItem? { store.pinned.first { $0.id == id } }

    private func binding<T>(_ key: WritableKeyPath<ClipItem, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.pinned.first { $0.id == id }?[keyPath: key] ?? fallback },
            set: { newValue in
                guard var item = store.pinned.first(where: { $0.id == id }) else { return }
                item[keyPath: key] = newValue
                store.updatePinned(item)
            }
        )
    }

    /// Kürzel schon an einem anderen Eintrag vergeben?
    private var conflict: Bool {
        guard let abbr = item?.abbreviation, !abbr.isEmpty else { return false }
        return store.abbreviated.contains { $0.id != id && $0.abbreviation == abbr }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil").foregroundStyle(Color.accentColor)
                Text(model.editingIsNew ? "NEUER TEXTBAUSTEIN" : "TEXTBAUSTEIN BEARBEITEN")
                    .clipFont(10, weight: .semibold)
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Picker("Seite", selection: Binding(
                    get: { item?.page ?? model.page },
                    set: { p in
                        if store.moveToPage(id, page: p) { model.selectPage(p); model.editingID = id } else { NSSound.beep() }
                    }
                )) {
                    ForEach(Array(0..<model.pageCount), id: \.self) { p in
                        Text("\(p + 1) · \(store.pageName(p))").tag(p)
                    }
                }
                .frame(width: 200)
                .controlSize(.small)
            }
            TextField(ClipPanelModel.titlePlaceholder, text: binding(\.title, fallback: ""))
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                TextField("#kürzel (optional)", text: Binding(
                    get: { item?.abbreviation ?? "" },
                    set: { raw in
                        guard var item = store.pinned.first(where: { $0.id == id }) else { return }
                        item.abbreviation = ClipItem.normalizeAbbreviation(raw)
                        store.updatePinned(item)
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                Text(conflict ? "Dieses Kürzel hat schon ein anderer Eintrag." : "Tippst du das Kürzel in einer App, wird es durch den Text ersetzt.")
                    .clipFont(10)
                    .foregroundStyle(conflict ? Color.orange : Color.secondary)
                    .lineLimit(2)
            }
            if item?.kind == .image, let item, let image = store.image(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                TextEditor(text: binding(\.text, fallback: ""))
                    .clipFont(13)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.15)))
                    .frame(maxHeight: .infinity)
            }
            HStack {
                Button(role: .destructive) { model.deleteEditing() } label: {
                    Label("Löschen", systemImage: "trash")
                }
                .help("Textbaustein endgültig löschen")
                Spacer()
                Button("Fertig") { model.closeEditor() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
