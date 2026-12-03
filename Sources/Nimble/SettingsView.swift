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
    @Published var tab: Tab = .general
    /// Kapitel der Anleitung, zu dem gesprungen werden soll
    @Published var guideSection: String?
    /// Fenster „Was ist neu“ (Klick auf die Versionsnummer unten)
    @Published var showWhatsNew = false

    enum Tab: Hashable { case general, docks, clipboard, shelf, system, recorder, guide }
}

struct SettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var sel = SettingsSelection.shared

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $sel.tab) {
                ModulesSettingsView(store: store, controller: controller)
                    .tabItem { Label("Allgemein", systemImage: "gearshape") }
                    .tag(SettingsSelection.Tab.general)
                if store.config.modules.docks {
                    docksArea
                        .tabItem { Label("Docks", systemImage: "dock.rectangle") }
                        .tag(SettingsSelection.Tab.docks)
                }
                if store.config.modules.clipboard {
                    ClipboardSettingsView(store: store, clips: ClipboardStore.shared, controller: controller)
                        .tabItem { Label("Zwischenablage", systemImage: "doc.on.clipboard") }
                        .tag(SettingsSelection.Tab.clipboard)
                    ShelfSettingsView(store: store, controller: controller)
                        .tabItem { Label("Ablage", systemImage: "tray") }
                        .tag(SettingsSelection.Tab.shelf)
                }
                if store.config.modules.system {
                    SystemSettingsView(store: store)
                        .tabItem { Label("Systemwerte", systemImage: "gauge.with.dots.needle.33percent") }
                        .tag(SettingsSelection.Tab.system)
                }
                if store.config.modules.recorder && ScreenRecorder.isSupported {
                    RecorderSettingsView(store: store, controller: controller)
                        .tabItem { Label("Aufnahme", systemImage: "record.circle") }
                        .tag(SettingsSelection.Tab.recorder)
                }
                GuideView()
                    .tabItem { Label("Anleitung", systemImage: "book") }
                    .tag(SettingsSelection.Tab.guide)
            }
            .padding(.top, 6)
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

    private var docksArea: some View {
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
            Section {
                DockPreview(dock: dock, style: store.effectiveStyle(for: dock))
            }
            general
            kindSection
            arrangement
            design
            if !dock.useGlobalStyle {
                StyleEditor(style: $dock.style, kind: dock.kind, circleRadius: dock.radius, collapse: dock.collapse)
            }
            content
        }
        .formStyle(.grouped)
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

    // 2. Eine Wahl statt mehrerer abhängiger Schalter – als Kacheln nebeneinander, spart auf kleinen Bildschirmen Höhe
    private var kindSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(DockKind.allCases) { kind in
                        KindTile(kind: kind, selected: dock.kind == kind) {
                            withAnimation(motion) { dock.kind = kind }
                        }
                    }
                }
                Text(dock.kind.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(dock.kind)
                    .transition(.opacity)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Art des Docks")
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82) }

    // 3. Nur die Optionen, die zur gewählten Art passen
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
                ColorPicker(kind.isCircle && !(kind.isFoldable && dock.collapse == .icon) ? "Farbe des Knopfs in der Mitte" : "Farbe des Knopfs",
                            selection: Binding(
                                get: { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) },
                                set: { dock.symbolHex = NSColor($0).hexString }
                            ), supportsOpacity: false)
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

    // 4. Design: gemeinsam oder eigenes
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

    // 5. Inhalt
    private var content: some View {
        Section {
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
                                .help("Link bearbeiten")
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
            Hint("Oder Apps, Ordner und Dateien aus dem Finder direkt auf das Dock ziehen – Links auch aus der Adresszeile des Browsers.")
        } header: {
            Text("Inhalt (\(dock.items.filter { !$0.isSeparator }.count))")
        }
    }

    private func moveItem(_ index: Int, by offset: Int) {
        let target = index + offset
        guard dock.items.indices.contains(target) else { return }
        dock.items.swapAt(index, target)
    }
}

// MARK: - Kachel für die Dock-Art

struct KindTile: View {
    let kind: DockKind
    let selected: Bool
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .frame(height: 24)
                    .scaleEffect(hover.on && !selected ? 1.08 : 1)
                Text(kind.title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 66)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hover.on ? 0.07 : 0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hover.on = inside } }
        .help(kind.summary)
    }
}

// MARK: - Vorschau des Docks oben in den Einstellungen

/// Kleine Bühne mit dem Dock, wie es gerade eingestellt ist – Art, Stil, Größe und Inhalt ändern sie sofort
struct DockPreview: View {
    let dock: DockConfig
    let style: DockStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Senkrechte Leiste (fest am Rand) – die Leiste an der Maus ist immer waagerecht
    private var vertical: Bool { !dock.kind.isCircle && dock.kind != .popupBar && dock.orientation == .vertical }
    private var items: [DockItem] { Array(dock.items.filter { !$0.isSeparator }.prefix(dock.kind.isCircle ? 8 : vertical ? 3 : 10)) }
    /// Vorschau etwas kleiner als echt, damit auch große Docks auf die Bühne passen
    private var icon: CGFloat { CGFloat(min(max(style.iconSize * 0.62, 18), 40)) }
    private var gap: CGFloat { CGFloat(min(style.spacing, 14)) * 0.7 }
    private var knob: Color { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.10), Color.clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content
                .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: dock.kind)
                .animation(reduceMotion ? nil : .snappy, value: style)
        }
        .frame(height: dock.kind.isCircle || vertical ? 150 : 96)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .topLeading) {
            Label(dock.kind.title, systemImage: dock.kind.symbol)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(8)
        }
        .listRowInsets(EdgeInsets())
        .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        if items.isEmpty {
            Text("Noch leer – zieh Apps aus dem Finder auf das Dock.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if dock.kind.isCircle {
            ZStack {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    let a = Double(i) / Double(items.count) * 2 * .pi - .pi / 2
                    let r = icon * 1.45
                    iconImage(item).offset(x: CGFloat(cos(a)) * r, y: CGFloat(sin(a)) * r)
                }
                Circle().fill(knob).frame(width: icon * 0.8, height: icon * 0.8)
                    .shadow(color: knob.opacity(0.5), radius: 6)
            }
        } else {
            let layout = vertical ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
            layout { ForEach(items) { iconImage($0) } }
                .padding(CGFloat(min(style.padding, 12)))
                .background(plate)
        }
    }

    private func iconImage(_ item: DockItem) -> some View {
        Image(nsImage: IconView.icon(for: item))
            .resizable()
            .interpolation(.high)
            .frame(width: icon, height: icon)
            .transition(.scale.combined(with: .opacity))
    }

    @ViewBuilder private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: CGFloat(min(style.cornerRadius, 22)), style: .continuous)
        switch style.background {
        case .liquidGlass:
            // Glas angedeutet: dünnes Material mit hellem Rand (sichtbar auf jedem Hintergrund)
            shape.fill(.ultraThinMaterial)
                .overlay(shape.strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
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
    func refresh() { granted = BadgeMonitor.hasPermission }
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
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        monitor = nil
        mouseMonitor = nil
        recording = false
        controller?.pauseHotKeys(false)
    }
}

struct HotKeyRecorder: View {
    @Binding var combo: HotKeyCombo?
    let controller: DockController
    @StateObject private var model = HotKeyRecorderModel()

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if model.recording {
                    model.stop()
                } else {
                    model.start(controller: controller) { newCombo in combo = newCombo }
                }
            } label: {
                Text(model.recording ? "Kombination drücken …" : (combo?.display ?? "Kein Kürzel"))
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
        // Maustaste (nicht links/rechts) zusammen mit ⌃ ⌥ ⇧ oder ⌘
        if event.type == .otherMouseDown {
            guard mods != 0, event.buttonNumber >= 2 else { return nil }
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
