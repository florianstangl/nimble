import SwiftUI
import AppKit
import ServiceManagement

// Hinweis: Hier wird bewusst kein @State verwendet, weil dieses Makro nur mit dem
// kompletten Xcode baut, nicht mit den Command Line Tools. Stattdessen kleine ObservableObjects.

final class SettingsSelection: ObservableObject {
    static let shared = SettingsSelection()
    @Published var id: UUID?
}

struct SettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var sel = SettingsSelection.shared

    private var selection: UUID? {
        get { sel.id }
        nonmutating set { sel.id = newValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                ModulesSettingsView(store: store)
                    .tabItem { Label("Module", systemImage: "square.grid.2x2") }
                if store.config.modules.docks {
                    mainArea
                        .tabItem { Label("Docks", systemImage: "dock.rectangle") }
                }
                if store.config.modules.clipboard {
                    ClipboardSettingsView(store: store, clips: ClipboardStore.shared, controller: controller)
                        .tabItem { Label("Zwischenablage", systemImage: "doc.on.clipboard") }
                }
                if store.config.modules.system {
                    SystemSettingsView(store: store)
                        .tabItem { Label("Systemwerte", systemImage: "gauge.with.dots.needle.33percent") }
                }
                if store.config.modules.motion {
                    MotionSettingsView(store: store)
                        .tabItem { Label("Bewegung", systemImage: "computermouse") }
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
        .frame(minWidth: 760, minHeight: 580)
        .onAppear {
            if selection == nil { selection = store.config.docks.first?.id }
        }
    }

    private var mainArea: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: $sel.id) {
                    ForEach(store.config.docks) { dock in
                        HStack {
                            Image(systemName: dock.mode == .popup ? "cursorarrow.rays" : "dock.rectangle")
                                .foregroundStyle(.secondary)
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
                Divider()
                HStack(spacing: 4) {
                    Button { addDock() } label: { Image(systemName: "plus") }
                        .help("Neues Dock")
                    Button { removeSelected() } label: { Image(systemName: "minus") }
                        .help("Ausgewähltes Dock löschen")
                        .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Alle Docks ein/aus").font(.caption).foregroundStyle(.secondary)
                    HotKeyRecorder(combo: Binding(
                        get: { store.config.toggleAllHotKey },
                        set: { store.config.toggleAllHotKey = $0 }
                    ), controller: controller)
                    Divider().padding(.vertical, 4)
                    BadgeSettings(store: store)
                }
                .padding(8)
            }
            .frame(minWidth: 210, idealWidth: 240, maxWidth: 290)

            Group {
                if let id = selection, store.index(of: id) != nil {
                    DockDetailView(dock: binding(for: id), store: store, controller: controller)
                        .id(id)
                } else {
                    HelpView()
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func binding(for id: UUID) -> Binding<DockConfig> {
        Binding(
            get: { store.config.docks.first { $0.id == id } ?? DockConfig(name: "") },
            set: { newValue in
                if let i = store.index(of: id) { store.config.docks[i] = newValue }
            }
        )
    }

    private func addDock() {
        selection = store.addNewDock()
    }

    private func removeSelected() {
        guard let id = selection else { return }
        selection = nil
        store.config.docks.removeAll { $0.id == id }
        selection = store.config.docks.first?.id
    }
}

// MARK: - Einstellungen eines Docks

struct DockDetailView: View {
    @Binding var dock: DockConfig
    @ObservedObject var store: DockStore
    let controller: DockController

    /// Bearbeitet entweder das globale Design oder das eigene Design dieses Docks
    private var styleBinding: Binding<DockStyle> {
        if dock.useGlobalStyle {
            return Binding(get: { store.config.globalStyle },
                           set: { store.config.globalStyle = $0 })
        }
        return $dock.style
    }

    private var isCircle: Bool {
        (dock.expand == .radial || dock.expand == .fan) && (dock.mode == .popup || dock.collapse != .never)
    }

    var body: some View {
        Form {
            // 1. Grundlegendes
            Section {
                TextField("Name", text: $dock.name)
                LabeledContent("Tastenkürzel") {
                    HotKeyRecorder(combo: $dock.hotKey, controller: controller)
                }
                if dock.mode == .pinned {
                    Toggle("Sichtbar", isOn: $dock.visible)
                }
            } header: {
                Text("Allgemein")
            }

            // 2. Verhalten: wo und wie erscheint das Dock?
            Section {
                Picker("Erscheint", selection: $dock.mode) {
                    Text("Fest an seinem Platz").tag(DockMode.pinned)
                    Text("Per Tastenkürzel an der Maus").tag(DockMode.popup)
                }
                if dock.mode == .pinned {
                    Picker("Zusammenklappen", selection: $dock.collapse) {
                        Text("Nie – immer offen").tag(DockCollapse.never)
                        Text("Zu einem Knopf").tag(DockCollapse.icon)
                        Text("Zu einem Stapel").tag(DockCollapse.stack)
                    }
                    if dock.collapse == .stack {
                        Picker("Stapel", selection: $dock.pileStyle) {
                            ForEach(PileStyle.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if dock.pileStyle == .tower {
                            Text("Ab 7 Apps neigt sich der Turm, beim Drüberfahren schwankt er kurz.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if dock.mode == .popup || dock.collapse != .never {
                    Picker(dock.mode == .popup ? "Form an der Maus" : "Beim Aufklappen", selection: $dock.expand) {
                        Text("Reihe").tag(DockExpand.line)
                        Text("Kreis").tag(DockExpand.radial)
                        if dock.mode == .pinned {
                            Text("Fächer").tag(DockExpand.fan)
                            Text("Regal").tag(DockExpand.rail)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if isCircle {
                    Toggle("Kreisgröße automatisch", isOn: Binding(
                        get: { dock.radius == 0 },
                        set: { dock.radius = $0 ? 0 : 110 }
                    ))
                    if dock.radius > 0 {
                        SliderRow(title: "Kreisgröße (Radius)", value: $dock.radius, range: 50...320, step: 5, unit: "pt")
                    }
                } else {
                    Picker("Richtung der Reihe", selection: $dock.orientation) {
                        Text("Waagerecht").tag(DockOrientation.horizontal)
                        Text("Senkrecht").tag(DockOrientation.vertical)
                    }
                    .pickerStyle(.segmented)
                    if dock.collapse != .never && dock.mode == .pinned {
                        Picker("Zusammengeklappt liegt", selection: $dock.anchor) {
                            ForEach(DockAnchor.allCases) { Text($0.label(horizontal: dock.orientation == .horizontal)).tag($0) }
                        }
                    }
                }
                if dock.collapse == .icon && dock.mode == .pinned {
                    ColorPicker("Farbe des Knopfs", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: dock.symbolHex) ?? .systemBlue) },
                        set: { dock.symbolHex = NSColor($0).hexString }
                    ), supportsOpacity: false)
                }
                Picker("Ebene", selection: $dock.level) {
                    Text("Über allen Fenstern").tag(DockLevel.front)
                    Text("Auf dem Schreibtisch (hinter Fenstern)").tag(DockLevel.desktop)
                }
                Text(behaviorHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Verhalten")
            }

            // 3. Aussehen
            Section {
                Toggle("Gleiches Design wie alle anderen Docks", isOn: Binding(
                    get: { dock.useGlobalStyle },
                    set: { useGlobal in
                        if !useGlobal { dock.style = store.config.globalStyle }
                        dock.useGlobalStyle = useGlobal
                    }
                ))
                if !dock.useGlobalStyle {
                    Button("Dieses Design für alle Docks übernehmen") {
                        store.applyStyleToAll(from: dock.id)
                    }
                }
                Text(dock.useGlobalStyle
                     ? "Änderungen am Design unten gelten für alle Docks mit diesem Haken."
                     : "Dieses Dock hat ein eigenes Design.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Design")
            }
            StyleEditor(style: styleBinding, circle: isCircle)

            if dock.mode == .pinned {
                Section {
                    Menu("Auf Bildschirm verschieben") {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                            Button(screen.localizedName) {
                                controller.move(dockID: dock.id, to: screen)
                            }
                        }
                    }
                    Text("Oder das Dock am Rand anfassen und an jede Stelle ziehen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Position")
                }
            }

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
                    Button("Trennstrich") {
                        dock.items.append(.separator())
                    }
                }
                Text("Tipp: Apps, Ordner oder Dateien aus dem Finder direkt an die gewünschte Stelle ziehen. Symbole im Dock lassen sich per Ziehen umsortieren, in ein anderes Dock schieben oder herausziehen, um sie zu entfernen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Inhalt (\(dock.items.filter { !$0.isSeparator }.count))")
            }
        }
        .formStyle(.grouped)
    }

    private var behaviorHint: String {
        if dock.mode == .popup {
            return isCircle
                ? "Das Kürzel öffnet die Apps im Kreis direkt um den Mauszeiger – kürzester Weg zu jeder App."
                : "Das Kürzel öffnet das Dock direkt an der Maus. Nach dem Start einer App verschwindet es wieder."
        }
        switch dock.collapse {
        case .never: return "Das Dock bleibt an seinem Platz. Das Kürzel blendet es aus und wieder ein."
        case .icon: return "Zusammengeklappt ist nur ein Knopf zu sehen. Beim Drüberfahren klappt das Dock auf."
        case .stack: return "Zusammengeklappt liegen die Apps als Stapel übereinander. Beim Drüberfahren fächern sie auf."
        }
    }

    private func moveItem(_ index: Int, by offset: Int) {
        let target = index + offset
        guard dock.items.indices.contains(target) else { return }
        dock.items.swapAt(index, target)
    }
}

// MARK: - Design-Einstellungen (Größe & Hintergrund)

struct StyleEditor: View {
    @Binding var style: DockStyle
    var circle: Bool = false

    private var solidColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(hex: style.tintHex) ?? .white) },
            set: { style.tintHex = NSColor($0).hexString }
        )
    }

    var body: some View {
        Section {
            SliderRow(title: "Dockgröße", value: $style.iconSize, range: 20...160, step: 2, unit: "pt")
            SliderRow(title: "Symbole vergrößern", value: $style.iconZoom, range: 1.0...1.3, step: 0.01, unit: "×", decimals: 2)
            Text("„Symbole vergrößern“ lässt die App-Symbole ihren Platz besser ausfüllen, ohne dass das Dock größer wird.")
                .font(.caption)
                .foregroundStyle(.secondary)
            SliderRow(title: "Rand innen", value: $style.padding, range: 0...30, step: 1, unit: "pt")
            SliderRow(title: "Abstand zwischen Symbolen", value: $style.spacing, range: 0...30, step: 1, unit: "pt")
            Toggle("Namen des Docks anzeigen", isOn: $style.showTitle)
        } header: {
            Text("Größe")
        }

        Section {
            Picker("Hintergrund", selection: $style.background) {
                ForEach(DockBackground.allCases) { Text($0.label).tag($0) }
            }
            if style.background == .solid {
                ColorPicker("Farbe", selection: solidColor, supportsOpacity: false)
            }
            if style.background != .none {
                SliderRow(title: "Deckkraft", value: $style.backgroundOpacity, range: 0.1...1.0, step: 0.05, unit: "%", percent: true)
                if !circle {
                    SliderRow(title: "Ecken abrunden", value: $style.cornerRadius, range: 0...40, step: 1, unit: "pt")
                }
                Toggle("Feiner Rand", isOn: $style.border)
                Toggle("Schatten", isOn: $style.shadow)
            }
        } header: {
            Text("Hintergrund")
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
            Toggle("Hinweis-Punkte anzeigen", isOn: Binding(
                get: { store.config.showBadges },
                set: { store.config.showBadges = $0 }
            ))
            .font(.caption)
            if store.config.showBadges && !permission.granted {
                Text("Braucht die Berechtigung „Bedienungshilfen“.")
                    .font(.caption2)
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
    private weak var controller: DockController?

    func start(controller: DockController, capture: @escaping @MainActor (HotKeyCombo) -> Void) {
        guard !recording else { return }
        self.controller = controller
        recording = true
        controller.pauseHotKeys(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.keyCode == 53 {           // Esc = abbrechen
                    self.stop()
                    return
                }
                if let combo = HotKeyCombo(event: event) {
                    capture(combo)
                    self.stop()
                } else {
                    NSSound.beep()                  // ohne ⌃ ⌥ ⇧ oder ⌘ (außer F-Tasten) nicht erlaubt
                }
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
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
        let code = Int(event.keyCode)
        let isFunctionKey = HotKeyLabels.functionKeys[code] != nil
        guard mods != 0 || isFunctionKey else { return nil }
        let label = HotKeyLabels.functionKeys[code]
            ?? HotKeyLabels.specialKeys[code]
            ?? (event.charactersIgnoringModifiers?.uppercased() ?? "?")
        self.init(keyCode: code, modifiers: mods, keyLabel: label)
    }
}

// MARK: - Hilfe

struct HelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dost").font(.title2.bold())
            Text("Links ein Dock auswählen oder mit + ein neues anlegen.")
            Divider()
            Text("Bedienung").font(.headline)
            Text("• Jedes Dock hat ein eigenes Kürzel: einmal drücken blendet es aus, nochmal drücken wieder ein.")
            Text("• Dock am Rand anfassen und verschieben, auch auf den zweiten Bildschirm.")
            Text("• Apps oder Ordner aus dem Finder auf ein Dock ziehen.")
            Text("• Design: pro Dock „Globales Design verwenden“ an, dann sehen alle Docks gleich aus.")
            Text("• Rote Punkte zeigen neue Nachrichten – wie im echten Dock (Berechtigung „Bedienungshilfen“ nötig).")
            Text("• Rechtsklick auf ein Symbol: sortieren, Trennstrich einfügen, verschieben, entfernen.")
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                Toggle("Kachel mit animierten Systemwerten anzeigen", isOn: $store.config.stats.tileVisible)
                Picker("Ebene", selection: $store.config.stats.tileLevel) {
                    ForEach(DockLevel.allCases) { Text($0.label).tag($0) }
                }
                Text("Die Kachel übernimmt das globale Design der Docks. Verschieben: am Rand anfassen und ziehen.")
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
                Text("Gezählt wird nur die Anzahl, nie der Inhalt. Für Tastenanschläge in anderen Apps braucht Dost die Berechtigung „Bedienungshilfen“ (dieselbe wie für die Hinweis-Punkte).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Auswertung") {
                Toggle("Dezente Kachel mit den heutigen Werten auf dem Bildschirm", isOn: $store.config.tracker.tileVisible)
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
