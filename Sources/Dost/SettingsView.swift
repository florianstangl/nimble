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

    enum Tab: Hashable { case general, docks, clipboard, system, motion }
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
                }
                if store.config.modules.system {
                    SystemSettingsView(store: store)
                        .tabItem { Label("Systemwerte", systemImage: "gauge.with.dots.needle.33percent") }
                        .tag(SettingsSelection.Tab.system)
                }
                if store.config.modules.motion {
                    MotionSettingsView(store: store)
                        .tabItem { Label("Bewegung", systemImage: "computermouse") }
                        .tag(SettingsSelection.Tab.motion)
                }
            }
            .padding(.top, 6)
            Divider()
            HStack {
                Text(Updater.versionLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                LoginItemToggle()
                Button("Update installieren …") { Updater.chooseAndInstall() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 780, minHeight: 600)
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
                BadgeSettings(store: store)
            } header: {
                Text("Für alle Docks")
            }

            StyleEditor(style: $store.config.globalStyle, kind: nil)

            Section {
                tip("Kürzel", "Ein Druck auf das Kürzel eines Docks blendet es ein, ein Klick daneben wieder aus.")
                tip("Verschieben", "⌘ gedrückt halten und das Dock ziehen – so klappt beim Greifen nichts auf. Geht auch auf einen zweiten Bildschirm. Ist das macOS-Dock dauerhaft eingeblendet, bleibt sein Bereich frei; ganz an den Rand geht es, wenn du es automatisch ausblenden lässt.")
                tip("Füllen", "Apps, Ordner oder Dateien aus dem Finder direkt auf ein Dock ziehen.")
                tip("Ordnen", "Rechtsklick auf ein Symbol: verschieben, Trennstrich einfügen, entfernen.")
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

// MARK: - Einstellungen eines Docks

struct DockDetailView: View {
    @Binding var dock: DockConfig
    @ObservedObject var store: DockStore
    let controller: DockController

    var body: some View {
        Form {
            general
            kindSection
            arrangement
            design
            if !dock.useGlobalStyle {
                StyleEditor(style: $dock.style, kind: dock.kind)
            }
            content
        }
        .formStyle(.grouped)
    }

    // 1. Name, Kürzel, Sichtbarkeit
    private var general: some View {
        Section {
            TextField("Name", text: $dock.name)
            LabeledContent("Tastenkürzel") {
                HotKeyRecorder(combo: $dock.hotKey, controller: controller)
            }
            if !dock.kind.isPopup {
                Toggle("Immer sichtbar", isOn: Binding(
                    get: { dock.visible },
                    set: { controller.setVisible(id: dock.id, $0) }
                ))
            }
            Text(dock.kind.isPopup
                 ? "Das Kürzel öffnet das Dock an der Maus. Ein Klick daneben oder der Start einer App schließt es."
                 : "Ist das Dock ausgeblendet, holt das Kürzel es kurz hervor – ein Klick daneben blendet es wieder aus.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Dock")
        }
    }

    // 2. Eine Wahl statt mehrerer abhängiger Schalter
    private var kindSection: some View {
        Section {
            ForEach(DockKind.allCases) { kind in
                Button { dock.kind = kind } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: kind.symbol)
                            .font(.system(size: 18))
                            .frame(width: 28)
                            .foregroundStyle(dock.kind == kind ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title).fontWeight(dock.kind == kind ? .semibold : .regular)
                            Text(kind.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if dock.kind == kind {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Art des Docks")
        }
    }

    // 3. Nur die Optionen, die zur gewählten Art passen
    @ViewBuilder
    private var arrangement: some View {
        let kind = dock.kind
        Section {
            if kind.isFoldable {
                Text("Solange du dieses Dock hier bearbeitest, bleibt es aufgeklappt – so siehst du Größe und Abstände sofort. Auch unter „Alle Docks“ bleibt es offen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Eingeklappt als", selection: $dock.collapse) {
                    Text("Knopf").tag(DockCollapse.icon)
                    Text("Stapel").tag(DockCollapse.stack)
                }
                .pickerStyle(.segmented)
                if dock.collapse == .icon {
                    ColorPicker("Farbe des Knopfs", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) },
                        set: { dock.symbolHex = NSColor($0).hexString }
                    ), supportsOpacity: false)
                }
            }
            if kind.isCircle {
                Toggle("Kreisgröße automatisch", isOn: Binding(
                    get: { dock.radius == 0 },
                    set: { dock.radius = $0 ? 0 : 110 }
                ))
                if dock.radius > 0 {
                    SliderRow(title: "Kreisgröße", value: $dock.radius, range: 30...320, step: 5, unit: "pt")
                }
                Text(dock.radius > 0
                     ? "Gilt auch für den Halbkreis am Bildschirmrand. Ist er sehr klein, rücken die Symbole dort zusammen."
                     : "Am Bildschirmrand öffnet der Kreis als Halbkreis, in einer Ecke als Viertelkreis.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    Text("Über allen Fenstern").tag(DockLevel.front)
                    Text("Auf dem Schreibtisch").tag(DockLevel.desktop)
                }
                if NSScreen.screens.count > 1 {
                    Menu("Auf Bildschirm verschieben") {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                            Button(screen.localizedName) { controller.move(dockID: dock.id, to: screen) }
                        }
                    }
                }
                Text("Verschieben: ⌘ gedrückt halten und das Dock an jede Stelle ziehen. Den Bereich eines dauerhaft eingeblendeten macOS-Docks lässt Dost frei.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Button("Dieses Design für alle Docks übernehmen") { store.applyStyleToAll(from: dock.id) }
                    .controlSize(.small)
            }
        } header: {
            Text("Design")
        }
    }

    // 5. Inhalt
    private var content: some View {
        Section {
            ForEach(Array(dock.items.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 8) {
                    if item.isSeparator {
                        Image(systemName: "minus")
                            .frame(width: 22, height: 22)
                            .foregroundStyle(.secondary)
                        Text("Trennstrich").foregroundStyle(.secondary)
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                            .resizable()
                            .frame(width: 22, height: 22)
                        Text(item.name)
                            .foregroundStyle(item.exists ? Color.primary : Color.secondary)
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
                if !dock.kind.isCircle {
                    Button("Trennstrich") { dock.items.append(.separator()) }
                }
            }
            Text("Oder Apps, Ordner und Dateien aus dem Finder direkt auf das Dock ziehen.")
                .font(.caption)
                .foregroundStyle(.secondary)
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

// MARK: - Design: fertiger Stil + Größe, Details unter „Feinjustieren“

struct StyleEditor: View {
    @Binding var style: DockStyle
    /// nil = gemeinsames Design (gilt für alle Arten)
    let kind: DockKind?
    @AppStorage("settings.feinjustieren") private var fineTune = false

    private var circle: Bool { kind?.isCircle ?? false }
    /// Magnet wirkt nur bei Leisten, die nicht eingeklappt werden
    private var magnetApplies: Bool { kind == nil || kind == .bar }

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
            SliderRow(title: "Größe", value: $style.iconSize, range: 20...160, step: 2, unit: "pt")
            if magnetApplies {
                Toggle("Magnet: Symbole wachsen unter der Maus", isOn: Binding(
                    get: { style.magnify > 0 },
                    set: { style.magnify = $0 ? 1.6 : 0 }
                ))
                if style.magnify > 0 {
                    SliderRow(title: "Stärke", value: $style.magnify, range: 1.2...2.2, step: 0.05, unit: "×", decimals: 2)
                    if kind == nil {
                        Text("Wirkt nur bei Docks der Art „Leiste“.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Toggle("Namen des Docks anzeigen", isOn: $style.showTitle)
            DisclosureGroup("Feinjustieren", isExpanded: $fineTune) {
                SliderRow(title: "Symbole füllen", value: $style.iconZoom, range: 1.0...1.3, step: 0.01, unit: "×", decimals: 2)
                SliderRow(title: "Rand innen", value: $style.padding, range: 0...30, step: 1, unit: "pt")
                SliderRow(title: "Abstand", value: $style.spacing, range: 0...30, step: 1, unit: "pt")
                if style.background != .none {
                    SliderRow(title: "Deckkraft", value: $style.backgroundOpacity, range: 0.1...1.0, step: 0.05, unit: "%", percent: true)
                    if !circle {
                        SliderRow(title: "Ecken", value: $style.cornerRadius, range: 0...40, step: 1, unit: "pt")
                    }
                    Toggle("Feiner Rand", isOn: $style.border)
                    Toggle("Schatten", isOn: $style.shadow)
                }
            }
        } header: {
            Text(kind == nil ? "Gemeinsames Design" : "Eigenes Design")
        } footer: {
            if kind == nil {
                Text("Gilt für jedes Dock, das kein eigenes Design hat.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
    var step: Double = 1
    var unit: String = ""
    var decimals: Int = 0
    var percent: Bool = false

    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: range, step: step)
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

// MARK: - Gemeinsame Aktionen (Fenster öffnen)

@MainActor
final class AppActions {
    static let shared = AppActions()
    var openConsole: (@MainActor () -> Void)?
    var openTracker: (@MainActor () -> Void)?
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
                    Toggle("Farbig (sonst schwarz/weiß wie die Menüleiste)", isOn: $store.config.stats.colorful)
                    Text("Tipp: Das Apple-Batteriesymbol blendest du unter Systemeinstellungen → Kontrollzentrum → Batterie aus.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Systemkachel") {
                Toggle("Systemkachel anzeigen", isOn: $store.config.stats.tileVisible)
                Picker("Ebene", selection: $store.config.stats.tileLevel) {
                    ForEach(DockLevel.allCases) { Text($0.label).tag($0) }
                }
                Text("Zeigt die Systemwerte animiert auf dem Bildschirm, im gemeinsamen Design der Docks. Verschieben: am Rand anfassen und ziehen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Systemkonsole") {
                Text("Zeigt live das Systemprotokoll, die Prozesse mit der meisten Last und die offenen Netzwerkverbindungen – also das, was im Hintergrund wirklich passiert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Bunt (sonst einfarbig grün)", isOn: $store.config.stats.consoleColorful)
                SliderRow(title: "Tempo des Protokolls", value: $store.config.stats.consoleSpeed, range: 2...40, step: 1, unit: "Zeilen/s")
                Button("Systemkonsole öffnen …") { AppActions.shared.openConsole?() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Reiter „Bewegung“

struct MotionSettingsView: View {
    @ObservedObject var store: DockStore

    var body: some View {
        Form {
            Section("Zähler") {
                Toggle("Klicks, Scrollen und Mausweg zählen", isOn: $store.config.tracker.enabled)
                Toggle("Auch Tastenanschläge zählen", isOn: $store.config.tracker.countKeys)
                    .disabled(!store.config.tracker.enabled)
                Text("Gezählt wird nur die Anzahl, nie der Inhalt. Für Tastenanschläge in anderen Apps braucht Dost die Berechtigung „Bedienungshilfen“.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Auswertung") {
                Toggle("Bewegungskachel mit den heutigen Werten anzeigen", isOn: $store.config.tracker.tileVisible)
                Button("Bewegungs-Statistik öffnen …") { AppActions.shared.openTracker?() }
                Button("Alle gezählten Werte löschen …", role: .destructive) {
                    let alert = NSAlert()
                    alert.messageText = "Alle Werte löschen?"
                    alert.informativeText = "Die gesamte Bewegungs-Statistik wird zurückgesetzt. Das lässt sich nicht rückgängig machen."
                    alert.addButton(withTitle: "Löschen")
                    alert.addButton(withTitle: "Abbrechen")
                    if alert.runModal() == .alertFirstButtonReturn { InputTracker.shared.resetAll() }
                }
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
            alert.informativeText = "Dost muss dafür im Ordner „Programme“ liegen.\n\n\(error.localizedDescription)"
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
