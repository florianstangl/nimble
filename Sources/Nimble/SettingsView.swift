import SwiftUI
import AppKit
import ServiceManagement

// Hinweis: Hier wird bewusst kein @State verwendet, weil dieses Makro nur mit dem
// kompletten Xcode baut, nicht mit den Command Line Tools. Stattdessen kleine ObservableObjects.

final class SettingsSelection: ObservableObject {
    static let shared = SettingsSelection()
    /// Eintrag „Alle Docks“ oben in der Liste
    static let allDocks = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    @Published var id: UUID?
    /// Gewählter Reiter – in einem eigenen Objekt, damit ein Reiterwechsel nur die Reiterleiste neu zeichnet
    /// und nicht jede Seite, die `SettingsSelection` beobachtet (Docks, Anleitung …). Siehe `PageStack`.
    let tabState = TabState()
    var tab: Tab {
        get { tabState.tab }
        set { tabState.tab = newValue }
    }
    /// Kapitel der Anleitung, zu dem gesprungen werden soll
    @Published var guideSection: String?
    /// Fenster „Was ist neu“ (Klick auf die Versionsnummer unten)
    @Published var showWhatsNew = false

    enum Tab: Hashable {
        case general, docks, clipboard, shelf, system, recorder, macros, guide

        /// Kapitel der Anleitung zu diesem Reiter (`GuideContent`)
        var guideSection: String? {
            switch self {
            case .general: "ueberblick"
            case .docks: "docks"
            case .clipboard: "zwischenablage"
            case .shelf: "ablage"
            case .system: "systemwerte"
            case .recorder: "aufnahme"
            case .macros: "makros"
            case .guide: nil
            }
        }
    }

    final class TabState: ObservableObject {
        @Published var tab: Tab = .general
    }
}

struct SettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var sel = SettingsSelection.shared
    @ObservedObject private var tabState = SettingsSelection.shared.tabState
    /// einmal gebaute Seiten bleiben im Fenster (siehe `PageStack`)
    @StateObject private var kept = KeptPages()

    /// Reiter in der Reihenfolge der Module unter „Allgemein“
    private var pages: [SettingsPage] {
        let m = store.config.modules
        var p = [SettingsPage(.general, "Allgemein") { AnyView(ModulesSettingsView(store: store, controller: controller)) }]
        if m.docks { p.append(SettingsPage(.docks, "Docks") { AnyView(DocksArea(store: store, controller: controller)) }) }
        if m.clipboard {
            p.append(SettingsPage(.clipboard, "Zwischenablage") {
                AnyView(ClipboardSettingsView(store: store, clips: ClipboardStore.shared, controller: controller))
            })
        }
        if m.shelf {
            p.append(SettingsPage(.shelf, "Ablage") { AnyView(ShelfSettingsView(store: store, controller: controller)) })
        }
        if m.recorder && ScreenRecorder.isSupported {
            p.append(SettingsPage(.recorder, "Aufnahme") { AnyView(RecorderSettingsView(store: store, controller: controller)) })
        }
        if m.system { p.append(SettingsPage(.system, "Systemwerte") { AnyView(SystemSettingsView(store: store)) }) }
        if m.macros { p.append(SettingsPage(.macros, "Makros") { AnyView(MacroSettingsView(store: store, controller: controller)) }) }
        p.append(SettingsPage(.guide, "Anleitung") { AnyView(GuideView()) })
        return p
    }

    var body: some View {
        let pages = self.pages
        // abgeschaltetes Modul gewählt → „Allgemein“ zeigen
        let current = pages.contains { $0.tab == tabState.tab } ? tabState.tab : .general
        VStack(spacing: 0) {
            TabBar(titles: pages.map(\.title), selected: pages.firstIndex { $0.tab == current } ?? 0) {
                tabState.tab = pages[$0].tab
            }
            .fixedSize()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                // Fragezeichen oben rechts: Anleitung zum gewählten Bereich (auf der Anleitung selbst nicht)
                if let section = current.guideSection {
                    Button { Guide.open(section) } label: {
                        Image(systemName: "questionmark.circle").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Anleitung zu diesem Bereich")
                    .accessibilityLabel("Anleitung zu diesem Bereich")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
            PageStack(current: current, pages: pages, kept: kept)
            Divider()
            HStack {
                HStack(spacing: 0) {
                    Button("Nimble \(Updater.currentVersion)") { sel.showWhatsNew = true }
                        .buttonStyle(.plain)
                        .help("Was ist neu?")
                        .onHover { inside in
                            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                        }
                    Text(" · " + Updater.creditLine)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                LoginItemToggle()
                Button("Nach Updates suchen") { UpdateCheck.shared.checkNow() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 780, minHeight: 600)
        .sheet(isPresented: $sel.showWhatsNew) {
            WhatsNewView { sel.showWhatsNew = false }
        }
        .onAppear {
            if sel.id == nil { sel.id = store.config.docks.first?.id ?? SettingsSelection.allDocks }
        }
    }
}

/// Reiter „Docks“: Liste links, Einstellungen des gewählten Docks rechts
struct DocksArea: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var sel = SettingsSelection.shared

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: $sel.id) {
                    Label("Alle Docks", systemImage: "rectangle.3.group")
                        .tag(SettingsSelection.allDocks)
                    Section("Deine Docks") {
                        ForEach(store.config.docks) { dock in
                            HStack {
                                Image(systemName: dock.kind.symbol)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)
                                Text(dock.name)
                                Spacer()
                                if let combo = dock.hotKey {
                                    Text(combo.display)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(dock.id)
                        }
                        .onMove { from, to in
                            store.config.docks.move(fromOffsets: from, toOffset: to)
                        }
                    }
                }
                Divider()
                HStack(spacing: 4) {
                    Button { sel.id = store.addNewDock() } label: { Image(systemName: "plus") }
                        .help("Neues Dock")
                    Button { removeSelected() } label: { Image(systemName: "minus") }
                        .help("Ausgewähltes Dock löschen")
                        .disabled(selectedDockIndex == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(minWidth: 200, idealWidth: 230, maxWidth: 280)

            Group {
                if let index = selectedDockIndex {
                    DockDetailView(dock: binding(for: store.config.docks[index].id), store: store, controller: controller)
                        .id(store.config.docks[index].id)
                } else {
                    AllDocksView(store: store, controller: controller)
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var selectedDockIndex: Int? {
        guard let id = sel.id else { return nil }
        return store.index(of: id)
    }

    private func binding(for id: UUID) -> Binding<DockConfig> {
        Binding(
            get: { store.config.docks.first { $0.id == id } ?? DockConfig(name: "") },
            set: { newValue in
                if let i = store.index(of: id) { store.config.docks[i] = newValue }
            }
        )
    }

    private func removeSelected() {
        guard let index = selectedDockIndex else { return }
        let dock = store.config.docks[index]
        let alert = NSAlert()
        alert.messageText = "Dock „\(dock.name)“ löschen?"
        alert.informativeText = "Die Apps selbst bleiben natürlich erhalten, nur dieses Dock verschwindet."
        alert.addButton(withTitle: "Löschen")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.config.docks.remove(at: index)
        sel.id = store.config.docks.first?.id ?? SettingsSelection.allDocks
    }
}

// MARK: - Seiten aufheben statt neu bauen

/// Die Seiten der Einstellungen sind groß (Formulare, Listen, Vorschauen). Eine TabView nimmt die Seite bei
/// jedem Reiterwechsel aus dem Fenster und baut/hängt die neue ein – das blockiert 50–200 ms, und genau dann
/// ruckelt die gleitende Glas-Markierung der Reiterleiste. Darum: jede Seite in einem eigenen NSHostingView,
/// beim ersten Öffnen gebaut, danach nur noch ein- und ausgeblendet (`isHidden`).
/// Wichtig: Eine Seite muss ihre Daten selbst beobachten (@ObservedObject), weil ihr Inhalt nach dem ersten
/// Bauen nicht mehr von außen ersetzt wird.
struct SettingsPage: Identifiable {
    let tab: SettingsSelection.Tab
    let title: String
    let make: () -> AnyView
    var id: SettingsSelection.Tab { tab }

    init(_ tab: SettingsSelection.Tab, _ title: String, make: @escaping () -> AnyView) {
        self.tab = tab
        self.title = title
        self.make = make
    }
}

final class KeptPages: ObservableObject {
    var views: [SettingsSelection.Tab: NSView] = [:]
}

/// Reiterleiste: jeder Reiter so breit wie sein Text. Der segmentierte SwiftUI-Picker macht alle Reiter so
/// breit wie den längsten („Zwischenablage“) und ragt mit sechs Reitern über das Fenster hinaus.
struct TabBar: NSViewRepresentable {
    let titles: [String]
    let selected: Int
    let choose: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var choose: (Int) -> Void = { _ in }
        @objc func changed(_ sender: NSSegmentedControl) { choose(sender.selectedSegment) }
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let seg = NSSegmentedControl(labels: titles, trackingMode: .selectOne,
                                     target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        seg.segmentDistribution = .fit
        seg.setAccessibilityLabel("Bereich")
        return seg
    }

    func updateNSView(_ seg: NSSegmentedControl, context: Context) {
        context.coordinator.choose = choose
        let now = (0..<seg.segmentCount).map { seg.label(forSegment: $0) ?? "" }
        if now != titles {
            seg.segmentCount = titles.count
            for (i, t) in titles.enumerated() { seg.setLabel(t, forSegment: i); seg.setWidth(0, forSegment: i) }
            seg.invalidateIntrinsicContentSize()
        }
        // nur bei echter Änderung setzen, sonst stockt die Glas-Markierung mitten im Gleiten
        if seg.selectedSegment != selected { seg.selectedSegment = selected }
    }
}

struct PageStack: NSViewRepresentable {
    let current: SettingsSelection.Tab
    let pages: [SettingsPage]
    let kept: KeptPages

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        updateNSView(box, context: context)
        // Die übrigen Seiten kurz nach dem Öffnen nacheinander vorbauen (unsichtbar) – dann ruckelt auch
        // der erste Wechsel nicht. Gestaffelt, damit das Fenster nie lange blockiert.
        let pages = self.pages, kept = self.kept
        for (i, page) in pages.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + Double(i) * 0.12) { [weak box] in
                guard let box, box.window != nil, kept.views[page.tab] == nil else { return }
                Self.build(page, in: box, kept: kept).isHidden = true
            }
        }
        return box
    }

    func updateNSView(_ box: NSView, context: Context) {
        // Seiten abgeschalteter Module freigeben
        for (tab, view) in kept.views where !pages.contains(where: { $0.tab == tab }) {
            view.removeFromSuperview()
            kept.views[tab] = nil
        }
        if kept.views[current] == nil, let page = pages.first(where: { $0.tab == current }) {
            Self.build(page, in: box, kept: kept)
        }
        for (tab, view) in kept.views { view.isHidden = tab != current }
    }

    @discardableResult
    private static func build(_ page: SettingsPage, in box: NSView, kept: KeptPages) -> NSView {
        let host = NSHostingView(rootView: page.make())
        host.sizingOptions = []          // füllt die Fläche, statt eine eigene Größe zu verlangen
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        kept.views[page.tab] = host
        return host
    }
}

// MARK: - „Alle Docks“: Kürzel, Hinweis-Punkte, gemeinsames Design

struct AllDocksView: View {
    @ObservedObject var store: DockStore
    let controller: DockController

    var body: some View {
        Form {
            Section {
                LabeledContent("Alle Docks ein/aus") {
                    HotKeyRecorder(combo: Binding(
                        get: { store.config.toggleAllHotKey },
                        set: { store.config.toggleAllHotKey = $0 }
                    ), controller: controller)
                }
                Toggle("Docks sperren", isOn: Binding(
                    get: { store.config.docksLocked },
                    set: { on in if on { controller.lockDocks() } else { controller.stopArranging(); store.config.docksLocked = false } }
                ))
                Hint("Gesperrt verschiebt Ziehen das ganze Dock. Umordnen: Rechtsklick → „Symbole anordnen“.",
                     more: "Gesperrt lassen sich Symbole nicht herausziehen, umsortieren oder entfernen – so verrutscht nichts aus Versehen. Neue Apps, Ordner und Links lassen sich trotzdem hinzufügen. „Symbole anordnen“ entsperrt die Docks kurz: Die Symbole wackeln leicht, und ist die Maus eine Weile nicht an den Docks, sperrt Nimble sie von selbst wieder. Schaltest du die Sperre hier aus, bleibt sie aus.")
                BadgeSettings(store: store)
            } header: {
                Text("Für alle Docks")
            }

            ScreenLayoutSection(store: store, controller: controller)

            StyleEditor(style: $store.config.globalStyle, kind: nil)

            Section {
                tip("Kürzel", "Ein Druck auf das Kürzel eines Docks blendet es ein, ein Klick daneben wieder aus.")
                tip("Verschieben", "Gesperrte Docks einfach ziehen – entsperrt mit gedrückter ⌘-Taste. Geht auch auf einen zweiten Bildschirm.")
                tip("Füllen", "Apps, Ordner oder Dateien aus dem Finder direkt auf ein Dock ziehen.")
                tip("Ordnen", "Rechtsklick → „Symbole anordnen“, dann Symbole ziehen oder per Rechtsklick entfernen.")
            } header: {
                Text("Bedienung")
            }
        }
        .formStyle(.grouped)
    }

    private func tip(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.medium)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Anordnung je Bildschirm-Aufbau

struct ScreenLayoutSection: View {
    @ObservedObject var store: DockStore
    let controller: DockController

    var body: some View {
        Section {
            Toggle("Anordnung je Bildschirm merken", isOn: $store.config.layoutPerScreen)
            if store.config.layoutPerScreen {
                ForEach(controller.savedLayouts, id: \.key) { l in
                    HStack {
                        Image(systemName: l.name == "Nur Laptop" ? "laptopcomputer" : "display.2")
                            .foregroundStyle(l.current ? Color.accentColor : .secondary)
                            .frame(width: 22)
                        Text(l.name)
                        if l.current {
                            Text("gerade aktiv").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !l.current {
                            Button("Übernehmen") { controller.applyLayout(key: l.key) }
                                .controlSize(.small)
                                .help("Lage, Sichtbarkeit und Ebene dieser Anordnung auf die jetzigen Bildschirme übertragen")
                            Button { store.config.screenLayouts[l.key] = nil } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Diese Anordnung vergessen")
                        }
                    }
                }
            }
        } header: {
            Text("Bildschirme")
        } footer: {
            Hint("Am Laptop andere Docks als am Schreibtisch – Nimble wechselt beim An- und Abstecken von selbst.",
                 more: "Für jeden Bildschirm-Aufbau merkt sich Nimble, wo jedes feste Dock liegt, ob es eingeblendet ist und ob es vor oder hinter den Fenstern liegt. Steckst du einen Bildschirm zum ersten Mal ab, holt Nimble dessen Docks an dieselbe Stelle des Laptops und legt sie hinter die Fenster. Was du dann änderst, gilt nur für diesen Aufbau. Mit „Übernehmen“ (oder Nimble-Menü → Bildschirm-Profil) holst du eine andere Anordnung auf die jetzigen Bildschirme.")
        }
    }
}

// MARK: - Einstellungen eines Docks

struct DockDetailView: View {
    @Binding var dock: DockConfig
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var links = LinkEditing.shared

    var body: some View {
        Form {
            general
            content
            kindSection
            arrangement
            design
            if !dock.useGlobalStyle {
                StyleEditor(style: $dock.style, kind: dock.kind, circleRadius: dock.radius, collapse: dock.collapse)
            }
        }
        .formStyle(.grouped)
        // Leeres Dock: Inhalt steht offen da und bleibt es, während man die ersten Apps hinzufügt
        .onAppear { if dock.items.isEmpty { contentFold.open = true } }
        .onChange(of: dock.items.isEmpty) { _, empty in if empty { contentFold.open = true } }
        // Optionen, die zur Art passen, gleiten weich herein statt zu springen
        .animation(motion, value: dock.kind)
        .animation(motion, value: dock.useGlobalStyle)
        .sheet(item: $links.draft) { draft in
            LinkEditorView(draft: draft, store: store) { links.draft = nil }
        }
    }

    // 1. Name, Kürzel, Sichtbarkeit
    private var general: some View {
        Section {
            TextField("Name", text: $dock.name)
            LabeledContent("Tastenkürzel") {
                HotKeyRecorder(combo: $dock.hotKey, controller: controller)
            }
            if !dock.kind.isPopup {
                Toggle("Eingeblendet", isOn: Binding(
                    get: { dock.visible },
                    set: { controller.setVisible(id: dock.id, $0) }
                ))
            }
            if dock.kind.isPopup && dock.hotKey == nil {
                Hint("Ohne Kürzel lässt sich dieses Dock nur über das Nimble-Menü öffnen.", color: .orange)
            } else {
                Hint(dock.kind.isPopup
                     ? "Das Kürzel öffnet das Dock an der Maus. Ein Klick daneben oder der Start einer App schließt es."
                     : "Das Kürzel blendet das Dock ein und aus. Ist es ausgeblendet, holt das Kürzel es kurz hervor – ein Klick daneben blendet es wieder aus.")
            }
        } header: {
            Text("Dock")
        }
    }

    @StateObject private var contentFold = ContentFold()

    // 2. Inhalt: erst die Apps wählen, dann einstellen. Sobald etwas drin ist, lässt er sich zuklappen
    private var content: some View {
        Section {
            if !dock.items.isEmpty { contentHeader }
            if dock.items.isEmpty || contentFold.open { contentRows }
        } header: {
            Text("Inhalt")
        }
    }

    /// Zeile zum Auf- und Zuklappen; zugeklappt zeigt sie die Symbole
    private var contentHeader: some View {
        let items = dock.items.filter { !$0.isSeparator }
        return Button {
            withAnimation(motion) { contentFold.open.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(contentFold.open ? 90 : 0))
                    .frame(width: 12)
                Text(items.count == 1 ? "1 Eintrag" : "\(items.count) Einträge")
                Spacer()
                if !contentFold.open {
                    HStack(spacing: 4) {
                        ForEach(items.prefix(10)) { item in
                            Image(nsImage: IconView.icon(for: item)).resizable().frame(width: 20, height: 20)
                        }
                        if items.count > 10 { Text("+\(items.count - 10)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(contentFold.open ? "Inhalt zuklappen" : "Apps, Ordner und Links hinzufügen, ordnen oder entfernen")
    }

    @ViewBuilder
    private var contentRows: some View {
        ForEach(Array(dock.items.enumerated()).filter { !(dock.kind.isCircle && $0.element.isSeparator) }, id: \.element.id) { index, item in
            HStack(spacing: 8) {
                if item.isSeparator {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.secondary)
                    Text("Trennstrich").foregroundStyle(.secondary)
                } else {
                    Image(nsImage: IconView.icon(for: item))
                        .resizable()
                        .frame(width: 22, height: 22)
                    Text(item.name)
                        .foregroundStyle(item.exists ? Color.primary : Color.secondary)
                    if item.isLink {
                        Text(item.title?.isEmpty == false ? item.linkHost : "Link")
                            .font(.caption).foregroundStyle(.secondary)
                        Button { links.begin(dockID: dock.id, item: item) } label: { Image(systemName: "pencil") }
                            .help(item.isMacro ? "Symbol ändern" : "Link bearbeiten")
                    }
                    if item.isFolder {
                        Text("Ordner").font(.caption).foregroundStyle(.secondary)
                    }
                    if !item.exists {
                        Text("nicht gefunden").font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer()
                Button { moveItem(index, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                Button { moveItem(index, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == dock.items.count - 1)
                Button { dock.items.remove(at: index) } label: { Image(systemName: "trash") }
            }
            .buttonStyle(.borderless)
        }
        HStack {
            Button("App hinzufügen …") {
                let id = dock.id
                controller.chooseApps { urls in controller.add(urls: urls, to: id) }
            }
            Button("Ordner hinzufügen …") {
                let id = dock.id
                controller.chooseApps(foldersOnly: true) { urls in controller.add(urls: urls, to: id) }
            }
            Button("Link hinzufügen …") { links.begin(dockID: dock.id) }
            if !dock.kind.isCircle {
                Button("Trennstrich") { dock.items.append(.separator()) }
            }
        }
        if store.config.modules.macros && !store.config.macros.isEmpty {
            Menu("Makro hinzufügen") {
                ForEach(store.config.macros) { macro in
                    Button(macro.displayName) { controller.add(macro: macro, to: dock.id) }
                        .disabled(dock.items.contains { $0.macroID == macro.id })
                }
            }
            .fixedSize()
        }
        Hint("Oder Apps, Ordner und Dateien aus dem Finder direkt auf das Dock ziehen – Links auch aus der Adresszeile des Browsers.")
    }

    // 3. Eine Wahl statt mehrerer abhängiger Schalter – als Kacheln nebeneinander, spart auf kleinen Bildschirmen Höhe
    private var kindSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(DockKind.allCases) { kind in
                        KindTile(kind: kind, selected: dock.kind == kind, dock: dock,
                                 style: store.effectiveStyle(for: dock),
                                 hovered: Binding(get: { hoveredKind == kind },
                                                  set: { on in
                                                      if on { hoveredKind = kind } else if hoveredKind == kind { hoveredKind = nil }
                                                  })) {
                            withAnimation(motion) { dock.kind = kind }
                        }
                    }
                }
                // Beschreibt die Kachel unter der Maus, sonst die gewählte Art
                let shown = hoveredKind ?? dock.kind
                Text(shown.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(shown)
                    .transition(.opacity)
                    .animation(.easeOut(duration: 0.12), value: shown)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Art des Docks")
        }
    }

    @StateObject private var hover = HoveredKind()
    private var hoveredKind: DockKind? {
        get { hover.kind }
        nonmutating set { hover.kind = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82) }

    // 4. Nur die Optionen, die zur gewählten Art passen
    @ViewBuilder
    private var arrangement: some View {
        let kind = dock.kind
        Section {
            if kind.isFoldable {
                Hint("Beim Bearbeiten bleibt das Dock aufgeklappt.", more: "Solange du dieses Dock hier bearbeitest, bleibt es aufgeklappt – so siehst du Größe und Abstände sofort. Auch unter „Alle Docks“ bleibt es offen.")
                Picker("Eingeklappt als", selection: $dock.collapse) {
                    Text("Knopf").tag(DockCollapse.icon)
                    Text("Stapel").tag(DockCollapse.stack)
                }
                .pickerStyle(.segmented)
            }
            // Der Knopf ist sichtbar: eingeklappt als Knopf und in der Mitte jedes offenen Kreises
            if (kind.isFoldable && dock.collapse == .icon) || kind.isCircle {
                let inMiddle = kind.isCircle && !(kind.isFoldable && dock.collapse == .icon)
                LabeledContent(inMiddle ? "Knopf in der Mitte" : "Knopf") {
                    HStack(spacing: 10) {
                        KnobSymbolPicker(symbol: $dock.knobSymbol, hex: dock.symbolHex,
                                         square: kind == .foldBar)
                        ColorPicker("Farbe", selection: Binding(
                            get: { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) },
                            set: { dock.symbolHex = NSColor($0).hexString }
                        ), supportsOpacity: false)
                        .labelsHidden()
                    }
                }
                SliderRow(title: "Knopfgröße", value: $dock.knobScale, range: 0.6...2, percent: true)
            }
            if kind.isCircle {
                Toggle("Kreisgröße automatisch", isOn: Binding(
                    get: { dock.radius == 0 },
                    set: { dock.radius = $0 ? 0 : 110 }
                ))
                if dock.radius > 0 {
                    SliderRow(title: "Kreisgröße", value: $dock.radius, range: 30...320, unit: "pt")
                }
                if kind.isPopup {
                    Hint("Der Kreis liegt um die Maus; nah am Bildschirmrand rückt er ganz auf den Bildschirm.")
                } else {
                    Hint(dock.radius > 0
                         ? "Gilt auch für den Halbkreis am Bildschirmrand. Ist er sehr klein, rücken die Symbole dort zusammen."
                         : "Am Bildschirmrand öffnet der Kreis als Halbkreis, in einer Ecke als Viertelkreis. Der Abstand der Symbole folgt „Größe“ und „Abstand“.")
                }
            } else {
                Picker("Richtung", selection: $dock.orientation) {
                    Text("Waagerecht").tag(DockOrientation.horizontal)
                    Text("Senkrecht").tag(DockOrientation.vertical)
                }
                .pickerStyle(.segmented)
                if kind == .foldBar {
                    Picker("Klappt auf nach", selection: $dock.anchor) {
                        Text(dock.orientation == .horizontal ? "rechts" : "unten").tag(DockAnchor.start)
                        Text(dock.orientation == .horizontal ? "links" : "oben").tag(DockAnchor.end)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if !kind.isPopup {
                Picker("Ebene", selection: $dock.level) {
                    Text("Vor den Fenstern").tag(DockLevel.front)
                    Text("Hinter den Fenstern").tag(DockLevel.desktop)
                }
                .pickerStyle(.segmented)
                if NSScreen.screens.count > 1 {
                    Menu("Auf Bildschirm verschieben") {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                            Button(screen.localizedName) { controller.move(dockID: dock.id, to: screen) }
                        }
                    }
                }
                Hint("Verschieben: Dock einfach ziehen – entsperrt mit gedrückter ⌘-Taste.",
                     more: "Den Bereich eines dauerhaft eingeblendeten macOS-Docks lässt Nimble frei; ganz an den Rand geht es, wenn du das macOS-Dock automatisch ausblenden lässt. „Hinter den Fenstern“ geht auch schnell per Rechtsklick aufs Dock.")
            }
        } header: {
            Text(kind.isCircle ? "Kreis" : "Anordnung")
        }
    }

    // 5. Design: gemeinsam oder eigenes
    private var design: some View {
        Section {
            Toggle("Eigenes Design für dieses Dock", isOn: Binding(
                get: { !dock.useGlobalStyle },
                set: { own in
                    if own { dock.style = store.config.globalStyle }
                    dock.useGlobalStyle = !own
                }
            ))
            if dock.useGlobalStyle {
                HStack {
                    Text("Nutzt das gemeinsame Design aller Docks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Gemeinsames Design ändern …") { SettingsSelection.shared.id = SettingsSelection.allDocks }
                        .controlSize(.small)
                }
            } else {
                Button("Als gemeinsames Design für alle Docks …") {
                    let alert = NSAlert()
                    alert.messageText = "Design für alle Docks übernehmen?"
                    alert.informativeText = "Dieses Design wird das gemeinsame Design. Alle Docks nutzen es danach – auch solche, die bisher ein eigenes Design hatten."
                    alert.addButton(withTitle: "Übernehmen")
                    alert.addButton(withTitle: "Abbrechen")
                    if alert.runModal() == .alertFirstButtonReturn { store.applyStyleToAll(from: dock.id) }
                }
                .controlSize(.small)
            }
        } header: {
            Text("Design")
        }
    }

    private func moveItem(_ index: Int, by offset: Int) {
        let target = index + offset
        guard dock.items.indices.contains(target) else { return }
        dock.items.swapAt(index, target)
    }
}

// MARK: - Kachel für die Dock-Art

/// Welche Art-Kachel gerade unter der Maus ist (ObservableObject, weil SwiftUI-Makros hier nicht gehen)
final class HoveredKind: ObservableObject {
    @Published var kind: DockKind?
}

/// Ist „Inhalt“ in den Dock-Einstellungen aufgeklappt?
final class ContentFold: ObservableObject {
    @Published var open = false
}

/// Vorn Symbol und Name der Art; unter der Maus klappt die Kachel um und zeigt das eigene Dock in dieser Art –
/// mit den eigenen Apps, Design und Knopf. So braucht es keine eigene Vorschau-Fläche.
struct KindTile: View {
    let kind: DockKind
    let selected: Bool
    let dock: DockConfig
    let style: DockStyle
    @Binding var hovered: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            FlipCard(angle: hovered ? 180 : 0, fade: reduceMotion) {
                VStack(spacing: 6) {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 20, weight: selected ? .semibold : .regular))
                        .frame(height: 24)
                    Text(kind.title)
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(selected ? Color.accentColor : .primary)
                .padding(.horizontal, 4)
            } back: {
                DockMiniature(dock: dock, kind: kind, style: style)
            }
            .frame(maxWidth: .infinity, minHeight: 70)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovered ? 0.07 : 0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(kind.title)
        .accessibilityLabel(kind.title)
    }
}

/// Karte mit Vorder- und Rückseite, die um die senkrechte Achse umklappt (bei „Bewegung reduzieren“: überblenden)
struct FlipCard<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let fade: Bool
    @ViewBuilder let front: Front
    @ViewBuilder let back: Back

    init(angle: Double, fade: Bool, @ViewBuilder _ front: () -> Front, @ViewBuilder back: () -> Back) {
        self.angle = angle
        self.fade = fade
        self.front = front()
        self.back = back()
    }

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        if fade {
            ZStack {
                front.opacity(angle < 90 ? 1 : 0)
                back.opacity(angle < 90 ? 0 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.15), value: angle)
        } else {
            ZStack {
                // Die Seiten wechseln genau auf halbem Weg – nie beide gleichzeitig sichtbar
                front.opacity(angle < 90 ? 1 : 0)
                back.opacity(angle < 90 ? 0 : 1)
                    .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .animation(.spring(response: 0.38, dampingFraction: 0.78), value: angle)
        }
    }
}

/// Das eigene Dock ganz klein in einer bestimmten Art – für die Rückseite der Kacheln
struct DockMiniature: View {
    let dock: DockConfig
    let kind: DockKind
    let style: DockStyle

    private let icon: CGFloat = 13
    private var knob: Color { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) }
    private var images: [NSImage] {
        let real = dock.items.filter { !$0.isSeparator }.prefix(kind.isCircle ? 7 : 4).map { IconView.icon(for: $0) }
        if !real.isEmpty { return Array(real) }
        let blank = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        return Array(repeating: blank, count: kind.isCircle ? 6 : 4)
    }

    var body: some View {
        ZStack {
            switch kind {
            case .bar, .popupBar:
                bar(images)
            case .foldBar:
                HStack(spacing: 4) {
                    KnobShape(color: knob, symbol: dock.knobSymbol, square: true).frame(width: icon + 2, height: icon + 2)
                    bar(Array(images.prefix(3)))
                }
            case .foldCircle, .popupCircle:
                circle
            }
            if kind.isPopup {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
                    .shadow(color: .white.opacity(0.8), radius: 1)
                    .offset(x: kind == .popupCircle ? 6 : 4, y: kind == .popupCircle ? 7 : 15)
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(_ imgs: [NSImage]) -> some View {
        HStack(spacing: 2.5) {
            ForEach(Array(imgs.enumerated()), id: \.offset) { _, img in tile(img) }
        }
        .padding(3)
        .background(MiniPlate(style: style, corner: 5))
    }

    private var circle: some View {
        let imgs = images
        return ZStack {
            ForEach(Array(imgs.enumerated()), id: \.offset) { i, img in
                let a = Double(i) / Double(imgs.count) * 2 * .pi - .pi / 2
                tile(img).offset(x: CGFloat(cos(a)) * 21, y: CGFloat(sin(a)) * 21)
            }
            KnobShape(color: knob, symbol: dock.knobSymbol, square: false).frame(width: 15, height: 15)
        }
        .frame(width: 58, height: 58)
    }

    private func tile(_ img: NSImage) -> some View {
        Image(nsImage: img).resizable().interpolation(.high).frame(width: icon, height: icon)
    }
}

/// Hintergrund der Mini-Leiste passend zum gewählten Stil
struct MiniPlate: View {
    let style: DockStyle
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        switch style.background {
        case .liquidGlass:
            shape.fill(.ultraThinMaterial).overlay(shape.strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75))
        case .frosted:
            shape.fill(.regularMaterial)
        case .dark:
            shape.fill(Color.black.opacity(0.75 * style.backgroundOpacity))
        case .solid:
            shape.fill(Color(nsColor: NSColor(hex: style.tintHex) ?? .white).opacity(style.backgroundOpacity))
        case .none:
            Color.clear
        }
    }
}

/// Der Knopf der Klapp- und Kreis-Docks in SwiftUI (gleiche Optik wie `DockHandleView`)
struct KnobShape: View {
    let color: Color
    let symbol: String?
    let square: Bool

    private func blend(_ other: NSColor, _ f: CGFloat) -> Color {
        let base = NSColor(color).usingColorSpace(.sRGB) ?? .systemBlue
        return Color(nsColor: base.blended(withFraction: f, of: other) ?? base)
    }

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            let shape = square ? AnyShape(RoundedRectangle(cornerRadius: d * 0.26, style: .continuous)) : AnyShape(Circle())
            ZStack {
                shape.fill(LinearGradient(colors: [blend(.white, 0.3), color, blend(.black, 0.22)],
                                          startPoint: .top, endPoint: .bottom))
                shape.fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .center))
                    .padding(d * 0.06)
                shape.stroke(Color.black.opacity(0.18), lineWidth: max(0.5, d * 0.03)).padding(d * 0.015)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: d * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
                }
            }
            .frame(width: d, height: d)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Wahl des Symbols im Knopf: Vorschau des Knopfs, ein Klick öffnet die Auswahl
struct KnobSymbolPicker: View {
    @Binding var symbol: String?
    let hex: String
    let square: Bool
    @StateObject private var open = Flag()

    private var color: Color { Color(nsColor: NSColor(hex: hex) ?? .systemBlue) }

    var body: some View {
        Button { open.on.toggle() } label: {
            HStack(spacing: 6) {
                KnobShape(color: color, symbol: symbol, square: square).frame(width: 22, height: 22)
                Text(symbol == nil ? "Ohne Symbol" : "Symbol")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.borderless)
        .help("Symbol im Knopf wählen")
        .popover(isPresented: $open.on, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 8), spacing: 6) {
                    cell(nil)
                    ForEach(DockKnobSymbols.all, id: \.self) { cell($0) }
                }
                Text("Ohne Symbol bleibt der Knopf schlicht in seiner Farbe.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }

    private func cell(_ name: String?) -> some View {
        let selected = symbol == name
        return Button {
            symbol = name
            open.on = false
        } label: {
            KnobShape(color: color, symbol: name, square: square)
                .frame(width: 24, height: 24)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(name == nil ? "Ohne Symbol" : name!)
    }
}

// MARK: - Design: fertiger Stil + Größe, Details unter „Feinjustieren“

struct StyleEditor: View {
    @Binding var style: DockStyle
    /// nil = gemeinsames Design (gilt für alle Arten)
    let kind: DockKind?
    @AppStorage("settings.feinjustieren") private var fineTune = false

    /// Für den Kreis zusätzlich: Größe von Hand (dann gilt „Abstand“ nicht) und eingeklappt als Stapel
    var circleRadius: Double = 0
    var collapse: DockCollapse = .never

    private var circle: Bool { kind?.isCircle ?? false }
    /// Magnet wirkt nur bei Leisten, die nicht eingeklappt werden
    private var magnetApplies: Bool { kind == nil || kind == .bar }
    /// Name des Docks: bei Leisten am Anfang, bei Klapp-Docks unter dem eingeklappten Knopf/Stapel.
    /// Kreis an der Maus und Leiste mit Magnet zeigen keinen Namen.
    private var titleApplies: Bool {
        guard let kind else { return true }
        if kind == .popupCircle { return false }
        if kind == .bar && style.magnify > 0 { return false }
        return true
    }
    private var titleLabel: String {
        kind?.isFoldable == true ? "Namen unter dem eingeklappten Dock zeigen" : "Namen des Docks anzeigen"
    }
    /// Ecken: Leisten und der eingeklappte Stapel; Kreise und der runde Knopf haben keine
    private var cornersApply: Bool {
        guard let kind else { return true }
        return !kind.isCircle || (kind == .foldCircle && collapse == .stack)
    }
    private var spacingApplies: Bool { !circle || circleRadius == 0 }

    private var look: Binding<DockLook> {
        Binding(get: { DockLook(style.background) }, set: { $0.apply(to: &style) })
    }

    private var solidColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(hex: style.tintHex) ?? .white) },
            set: { style.tintHex = NSColor($0).hexString }
        )
    }

    var body: some View {
        Section {
            Picker("Stil", selection: look) {
                ForEach(DockLook.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if style.background == .solid {
                ColorPicker("Farbe", selection: solidColor, supportsOpacity: false)
            }
            SliderRow(title: "Größe", value: $style.iconSize, range: 20...160, unit: "pt")
            if magnetApplies {
                Toggle("Magnet: Symbole wachsen unter der Maus", isOn: Binding(
                    get: { style.magnify > 0 },
                    set: { style.magnify = $0 ? 1.6 : 0 }
                ))
                if style.magnify > 0 {
                    SliderRow(title: "Stärke", value: $style.magnify, range: 1.2...2.2, unit: "×", decimals: 2)
                }
            }
            if titleApplies {
                Toggle(titleLabel, isOn: $style.showTitle)
            }
            DisclosureGroup("Feinjustieren", isExpanded: $fineTune) {
                SliderRow(title: "Symbole füllen", value: $style.iconZoom, range: 1.0...1.3, unit: "×", decimals: 2)
                SliderRow(title: "Innenabstand", value: $style.padding, range: 0...30, unit: "pt")
                if spacingApplies {
                    SliderRow(title: "Abstand der Symbole", value: $style.spacing, range: 0...30, unit: "pt")
                }
                if style.background != .none {
                    SliderRow(title: "Deckkraft", value: $style.backgroundOpacity, range: 0.1...1.0, unit: "%", percent: true)
                    if cornersApply {
                        SliderRow(title: kind == .foldCircle ? "Ecken des Stapels" : "Ecken", value: $style.cornerRadius, range: 0...40, unit: "pt")
                    }
                    Toggle("Umrandung", isOn: $style.border)
                    Toggle("Schatten", isOn: $style.shadow)
                }
            }
        } header: {
            Text(kind == nil ? "Gemeinsames Design" : "Eigenes Design")
        } footer: {
            if kind == nil {
                Hint("Gilt für jedes Dock ohne eigenes Design.", more: "Der Magnet wirkt nur bei Leisten, Ecken nicht bei Kreisen; Kreise an der Maus und Leisten mit Magnet zeigen keinen Namen.")
            } else if kind == .bar && style.magnify > 0 {
                Hint("Mit Magnet zeigt die Leiste keinen Namen.")
            }
        }
    }
}

// MARK: - Hinweis-Punkte aus dem echten Dock

@MainActor
final class PermissionState: ObservableObject {
    @Published var granted = BadgeMonitor.hasPermission
    /// nur bei echter Änderung melden – @Published zeichnet sonst bei jeder Abfrage (alle 2 s) die Seite neu
    func refresh() {
        let now = BadgeMonitor.hasPermission
        if now != granted { granted = now }
    }
}

struct BadgeSettings: View {
    @ObservedObject var store: DockStore
    @StateObject private var permission = PermissionState()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Hinweis-Punkte an App-Symbolen (neue Nachrichten wie im echten Dock)", isOn: Binding(
                get: { store.config.showBadges },
                set: { store.config.showBadges = $0 }
            ))
            if store.config.showBadges && !permission.granted {
                Text("Braucht die Berechtigung „Bedienungshilfen“.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Erlauben …") {
                        BadgeMonitor.requestPermission()
                        BadgeMonitor.openPrivacySettings()
                    }
                    Button("Prüfen") { permission.refresh() }
                }
                .controlSize(.small)
            }
        }
        .onAppear { permission.refresh() }
    }
}

// MARK: - Schieberegler mit Wertanzeige

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit: String = ""
    var decimals: Int = 0
    var percent: Bool = false

    var body: some View {
        HStack {
            Text(title)
            // Stufenlos: ohne `step` zeichnet macOS keine Striche. Ganze Punkte trotzdem runden,
            // damit Symbole nicht auf halben Pixeln (unscharf) landen.
            Slider(value: Binding(get: { value },
                                  set: { value = decimals == 0 && !percent ? $0.rounded() : $0 }), in: range)
            Text(formatted)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    private var formatted: String {
        if percent { return "\(Int((value * 100).rounded())) %" }
        if decimals > 0 { return String(format: "%.\(decimals)f\(unit)", value) }
        return "\(Int(value.rounded())) \(unit)"
    }
}

// MARK: - Tastenkürzel aufnehmen

@MainActor
final class HotKeyRecorderModel: ObservableObject {
    @Published var recording = false
    private var monitor: Any?
    private var mouseMonitor: Any?
    private weak var controller: DockController?

    func start(controller: DockController, capture: @escaping @MainActor (HotKeyCombo) -> Void) {
        guard !recording else { return }
        self.controller = controller
        recording = true
        controller.pauseHotKeys(true)
        let take: @MainActor (NSEvent) -> Void = { [weak self] event in
            guard let self, self.recording else { return }
            if event.type == .keyDown && event.keyCode == 53 {   // Esc = abbrechen
                self.stop()
                return
            }
            if let combo = HotKeyCombo(event: event) {
                capture(combo)
                self.stop()
            } else {
                NSSound.beep()      // ohne ⌃ ⌥ ⇧ oder ⌘ (außer F-Tasten) nicht erlaubt
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated { take(event) }
            return nil
        }
        // Maustaste auch, wenn der Zeiger gerade nicht über dem Einstellungsfenster ist
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { event in
            MainActor.assumeIsolated { take(event) }
        }
        // Touchpad-Geste (allein oder mit ⌃ ⌥ ⇧ ⌘)
        TrackpadGestures.shared.startRecording { [weak self] gesture, mods in
            guard let self, self.recording else { return }
            capture(HotKeyCombo(gesture: gesture, modifiers: mods))
            self.stop()
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        monitor = nil
        mouseMonitor = nil
        TrackpadGestures.shared.stopRecording()
        recording = false
        controller?.pauseHotKeys(false)
    }
}

struct HotKeyRecorder: View {
    @Binding var combo: HotKeyCombo?
    let controller: DockController
    @StateObject private var model = HotKeyRecorderModel()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            buttons
            if !model.recording, let combo, combo.mouseButton != nil, !AXIsProcessTrusted() {
                Text("Kürzel mit Maustaste brauchen die Freigabe „Bedienungshilfen“.")
                    .font(.caption).foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing)
            } else if !model.recording, let warning = combo?.gestureWarning {
                Text(warning)
                    .font(.caption).foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !model.recording, let warning = combo?.bareMouseWarning {
                Text(warning)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button {
                if model.recording {
                    model.stop()
                } else {
                    model.start(controller: controller) { newCombo in combo = newCombo }
                }
            } label: {
                Text(model.recording ? "Tasten oder Geste …" : (combo?.display ?? "Kein Kürzel"))
                    .frame(minWidth: 120)
            }
            if combo != nil && !model.recording {
                Button { combo = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Kürzel entfernen")
            }
        }
    }
}

extension HotKeyCombo {
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = 0
        if flags.contains(.control) { mods |= HotKeyLabels.control }
        if flags.contains(.option) { mods |= HotKeyLabels.option }
        if flags.contains(.shift) { mods |= HotKeyLabels.shift }
        if flags.contains(.command) { mods |= HotKeyLabels.command }
        // Maustaste (nicht links/rechts), allein oder mit ⌃ ⌥ ⇧ ⌘
        if event.type == .otherMouseDown {
            guard event.buttonNumber >= 2 else { return nil }
            self.init(keyCode: -1, modifiers: mods, keyLabel: HotKeyCombo.mouseLabel(event.buttonNumber),
                      mouseButton: event.buttonNumber)
            return
        }
        let code = Int(event.keyCode)
        let isFunctionKey = HotKeyLabels.functionKeys[code] != nil
        guard mods != 0 || isFunctionKey else { return nil }
        let label = HotKeyLabels.functionKeys[code]
            ?? HotKeyLabels.specialKeys[code]
            ?? (event.charactersIgnoringModifiers?.uppercased() ?? "?")
        self.init(keyCode: code, modifiers: mods, keyLabel: label)
    }
}

// MARK: - Reiter „Systemwerte“

struct SystemSettingsView: View {
    @ObservedObject var store: DockStore

    var body: some View {
        Form {
            Section("Menüleiste") {
                Toggle("Systemwerte oben in der Menüleiste anzeigen", isOn: $store.config.stats.menuBar)
                if store.config.stats.menuBar {
                    Toggle("CPU", isOn: $store.config.stats.showCPU)
                    Toggle("GPU", isOn: $store.config.stats.showGPU)
                    Toggle("Arbeitsspeicher (RAM)", isOn: $store.config.stats.showRAM)
                    Toggle("Freier Festplattenspeicher", isOn: $store.config.stats.showDisk)
                    Toggle("Akku mit Füllanzeige", isOn: $store.config.stats.showBattery)
                    Toggle("Lüfter in Prozent (nur Macs mit Lüfter)", isOn: $store.config.stats.showFan)
                    Toggle("Farbig (sonst schwarz/weiß wie die Menüleiste)", isOn: $store.config.stats.colorful)
                    Text("Tipp: Das Apple-Batteriesymbol blendest du unter Systemeinstellungen → Kontrollzentrum → Batterie aus.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Text("Systemkachel, Systemkonsole und Bewegungszähler sind ab Nimble 0.33 in die eigene App „Puls“ umgezogen. Nimble bleibt beim konzentrierten Arbeiten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Beim Anmelden starten


@MainActor
final class LoginItemState: ObservableObject {
    @Published var enabled = SMAppService.mainApp.status == .enabled

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Autostart ließ sich nicht ändern"
            alert.informativeText = "Nimble muss dafür im Ordner „Programme“ liegen.\n\n\(error.localizedDescription)"
            alert.runModal()
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

struct LoginItemToggle: View {
    @StateObject private var state = LoginItemState()

    var body: some View {
        Toggle("Beim Anmelden starten", isOn: Binding(get: { state.enabled }, set: { state.set($0) }))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .padding(.trailing, 8)
    }
}
