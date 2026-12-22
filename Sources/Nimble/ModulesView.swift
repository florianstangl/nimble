import SwiftUI
import AppKit
import Combine

// MARK: - Module (Willkommen + Reiter „Module“)

struct ModuleInfo: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let text: String
}

enum ModuleCatalog {
    static let all: [ModuleInfo] = [
        ModuleInfo(id: "docks", title: "Docks", symbol: "dock.rectangle",
                   text: "Zusätzliche Docks für Arbeit, KI oder Admin – als feste Leiste, zum Aufklappen oder per Kürzel direkt an der Maus, als Reihe oder Kreis."),
        ModuleInfo(id: "clipboard", title: "Zwischenablage", symbol: "doc.on.clipboard",
                   text: "Verlauf für Texte und Bilder, angeheftete Einträge mit ⌘1–0, #Kürzel für Textbausteine und Bildschirmfotos. Öffnen mit ⌃⌥V oder Strg doppelt tippen."),
        ModuleInfo(id: "shelf", title: "Ablage für Dateien", symbol: "tray.and.arrow.down",
                   text: "Zwischenparkplatz für Dateien: ablegen, in Ruhe Ordner oder App wechseln, dann ans Ziel ziehen. Öffnen durch Schütteln der Maus beim Ziehen oder ⌃⌥A. Dazu ⌘X im Finder zum Verschieben."),
        ModuleInfo(id: "recorder", title: "Bildschirmaufnahme", symbol: "record.circle",
                   text: "Bereich, Fenster oder Bildschirm als Video – mit Mikrofon und Systemton, leuchtendem Rahmen, Pause und Schneiden. Ab macOS 15."),
        ModuleInfo(id: "system", title: "Systemwerte", symbol: "gauge.with.dots.needle.33percent",
                   text: "CPU, GPU, RAM, freier Festplattenspeicher, Akku und Lüfter oben in der Menüleiste."),
        ModuleInfo(id: "mic", title: "Mikrofon", symbol: "mic",
                   text: "Mikrofon-Symbol in der Menüleiste: Ein Klick zeigt, welches Mikrofon gerade aufnimmt und für welche App – und stellt die Toneingabe um."),
        ModuleInfo(id: "macros", title: "Makros", symbol: "wand.and.stars",
                   text: "Mehrere Schritte mit einem Tastenkürzel – z. B. einen Slack-Channel öffnen und deinen Text mit dem kopierten Link einsetzen. Abschicken musst du selbst.")
    ].filter { $0.id != "recorder" || ScreenRecorder.isSupported }
}

extension ModulesConfig {
    func isOn(_ id: String) -> Bool {
        switch id {
        case "docks": return docks
        case "clipboard": return clipboard
        case "shelf": return shelf
        case "system": return system
        case "recorder": return recorder
        case "mic": return mic
        case "macros": return macros
        default: return false
        }
    }

    mutating func set(_ id: String, _ on: Bool) {
        switch id {
        case "docks": docks = on
        case "clipboard": clipboard = on
        case "shelf": shelf = on
        case "system": system = on
        case "recorder": recorder = on
        case "mic": mic = on
        case "macros": macros = on
        default: break
        }
    }
}

struct ModuleToggleRow: View {
    @ObservedObject var store: DockStore
    let info: ModuleInfo

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: info.symbol)
                .font(.system(size: 22))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(info.title).font(.headline)
                Text(info.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Toggle("", isOn: Binding(
                get: { store.config.modules.isOn(info.id) },
                set: { store.config.modules.set(info.id, $0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
        .padding(.vertical, 4)
    }
}

/// Reiter „Allgemein“: Module, Sichern & Übertragen, Zurücksetzen
struct ModulesSettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    /// nur zum Umschalten des Reiters – nicht beobachten, sonst baut jeder Reiterwechsel diese Seite neu
    private var sel: SettingsSelection { .shared }

    var body: some View {
        Form {
            Section {
                ForEach(ModuleCatalog.all) { ModuleToggleRow(store: store, info: $0) }
            } header: {
                Text("Module")
            } footer: {
                Hint("Ausgeschaltete Module laufen gar nicht – kein Fenster, kein Kürzel, keine Rechenzeit.")
            }

            if store.config.modules.mic {
                Section {
                    LabeledContent("Mikrofon-Menü öffnen") {
                        HotKeyRecorder(combo: $store.config.micHotKey, controller: controller)
                    }
                } header: {
                    Text("Mikrofon")
                } footer: {
                    Hint("Öffnet das Menü am Mikrofon-Symbol – oder an der Maus, wenn das Symbol gerade nicht zu sehen ist (z. B. hinter der Kamera-Aussparung).")
                }
            }

            if store.config.modules.docks {
                Section {
                    DockSplitCard(store: store, controller: controller) { sel.tab = .docks }
                        .padding(.vertical, 4)
                } header: {
                    Text("macOS-Dock aufteilen")
                }
            }

            UpdateSettingsSection()

            Section {
                Button("Einrichtung erneut durchgehen …") { (NSApp.delegate as? AppDelegate)?.openWelcome() }
            } header: {
                Text("Einrichtung")
            }

            Section {
                HStack {
                    Button("Einstellungen sichern …") { SettingsTransfer.export() }
                    Button("Einstellungen laden …") { SettingsTransfer.import(controller: controller) }
                }
            } header: {
                Text("Sichern & Übertragen")
            } footer: {
                Hint("Alle Einstellungen in einer Datei – für einen neuen Mac.", more: "Gesichert werden Docks mit Position und Design, Kürzel, Module, Makros und Textbausteine. Der Verlauf der Zwischenablage bleibt privat und wird nicht gesichert.")
            }

            Section {
                Button("Alles zurücksetzen …", role: .destructive) { SettingsTransfer.resetAll(controller: controller) }
            } header: {
                Text("Zurücksetzen")
            } footer: {
                Hint("Entfernt alle Docks und setzt Design, Kürzel und Module auf Anfang. Textbausteine, Makros und Verlauf bleiben.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - „Deine Docks“: macOS-Dock aufteilen, anpassen, zurücksetzen

/// Einstieg für die Docks – im Willkommensfenster und unter Einstellungen → Allgemein.
/// Nichts passiert automatisch: Docks entstehen erst, wenn man „macOS-Dock aufteilen“ drückt.
struct DockSplitCard: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    /// Öffnet die Dock-Einstellungen (mit dem gerade gewählten Dock)
    let openDockSettings: @MainActor () -> Void
    /// In der Einrichtung: zusätzlich „Selbst anlegen“, und die aufgeteilten Docks werden gleich gesperrt
    var inSetup = false

    private var split: [DockConfig] { store.config.docks.filter(\.fromSplit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if split.isEmpty {
                HStack {
                    Button("macOS-Dock aufteilen") { SettingsTransfer.splitMacDock(controller: controller, lock: inSetup) }
                        .buttonStyle(.borderedProminent)
                    if inSetup {
                        Button("Selbst ein Dock anlegen") {
                            SettingsSelection.shared.id = store.addNewDock()
                            openDockSettings()
                        }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Nimble verteilt die Apps aus deinem macOS-Dock auf Docks nach Themen. Dein macOS-Dock bleibt unverändert.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    MoreButton(text: "Themen sind Browser, Kommunikation, Arbeit, KI, Medien und System. Jedes Thema wird eine Leiste am Bildschirmrand, wie dein gewohntes Dock. Ob ein Dock lieber als Knopf, Kreis oder per Kürzel an der Maus erscheint, stellst du danach unter Einstellungen → Docks ein. Die Docks sind nur eine Kopie – dein macOS-Dock bleibt, wie es ist.")
                }
            } else {
                Label("\(split.count) Docks angelegt: \(split.map(\.name).joined(separator: ", "))",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if inSetup && store.config.docksLocked {
                    Label("Die Docks sind gesperrt: Ein Klick öffnet die App, Ziehen verschiebt das ganze Dock. Zum Umordnen per Rechtsklick „Symbole anordnen“ wählen.",
                          systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Docks anpassen …") {
                        SettingsSelection.shared.id = split.first?.id
                        openDockSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Zurücksetzen") { SettingsTransfer.removeSplit(controller: controller) }
                }
                Text("„Zurücksetzen“ entfernt die aufgeteilten Docks wieder – danach ist alles wie vorher, und du kannst deine Docks selbst gestalten.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Einrichtung beim ersten Start

/// Schritt-für-Schritt-Einrichtung (angelehnt an Vorssaint): Module wählen, die wichtigsten Einstellungen,
/// Berechtigungen direkt vergeben. Jeder Schritt ist sofort wirksam, alles lässt sich überspringen.
@MainActor
final class SetupState: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, modules, clipboard, shelf, docks, permissions, done }
    @Published var step: Step = .welcome
    @Published var trashOldApp = Migration.oldAppInstalled
    @Published var accessibility = BadgeMonitor.hasPermission
    @Published var screen = ScreenCapture.hasPermission
    let migrated = Migration.didCopy

    func refresh() {
        accessibility = BadgeMonitor.hasPermission
        screen = ScreenCapture.hasPermission
    }

    /// Schritte, die zu den gewählten Modulen passen
    func steps(_ m: ModulesConfig) -> [Step] {
        Step.allCases.filter {
            switch $0 {
            case .clipboard: return m.clipboard
            case .shelf: return m.shelf
            case .docks: return m.docks
            default: return true
            }
        }
    }
}

struct SetupView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    let openDockSettings: @MainActor () -> Void
    let onDone: @MainActor () -> Void
    @StateObject private var state = SetupState()
    @StateObject private var login = LoginItemState()
    @ObservedObject private var updates = UpdateCheck.shared
    /// Pins für den Hinweis „aus Dost übernommen“ (Prüfprogramme geben einen Testspeicher)
    @ObservedObject var clips: ClipboardStore

    private var steps: [SetupState.Step] { state.steps(store.config.modules) }
    private var index: Int { steps.firstIndex(of: state.step) ?? 0 }
    private var cfg: Binding<ClipboardConfig> { $store.config.clipboard }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                page
                    .padding(.horizontal, 36)
                    .padding(.top, 34)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 640, height: min(620, (NSScreen.main?.visibleFrame.height ?? 800) - 60))
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in state.refresh() }
    }

    // MARK: Seiten

    @ViewBuilder
    private var page: some View {
        switch state.step {
        case .welcome: welcome
        case .modules: modules
        case .clipboard: clipboard
        case .shelf: shelf
        case .docks: docks
        case .permissions: permissions
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon).resizable().frame(width: 96, height: 96)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Willkommen bei Nimble").font(.largeTitle.bold())
                Text("Dock your stuff").font(.title3).foregroundStyle(.secondary)
            }
            Text("Zusätzliche Docks, eine Zwischenablage mit Pins und #Kürzeln, eine Ablage für Dateien und Systemwerte in der Menüleiste – alles offline, ohne Konto, ohne Tracking.")
                .fixedSize(horizontal: false, vertical: true)
            Text("In ein paar Schritten richtest du ein, was du brauchst, und vergibst gleich die nötigen Berechtigungen. Jeder Schritt lässt sich überspringen und später in den Einstellungen ändern.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if state.migrated {
                card(color: .green) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Deine Einstellungen aus Dost sind übernommen").font(.headline)
                            Text("\(store.config.docks.count) Docks, \(clips.pinned.count) Pins und alle Kürzel. Die Schritte zeigen deine bisherigen Werte.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
        }
        .onAppear { clips.loadIfNeeded() }
    }

    private var modules: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Was soll Nimble für dich tun?", "Ausgeschaltete Module laufen gar nicht – kein Fenster, kein Kürzel, keine Rechenzeit.")
            ForEach(ModuleCatalog.all) { info in
                card { ModuleToggleRow(store: store, info: info) }
            }
        }
    }

    private var clipboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Zwischenablage", "Die wichtigsten Einstellungen – alles Weitere unter Einstellungen → Zwischenablage.")
            card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("Zwischenablage öffnen"); Spacer(); HotKeyRecorder(combo: cfg.hotKey, controller: controller) }
                    DoubleTapPicker(key: cfg.doubleTapKey)
                    Toggle("Ausgewählten Eintrag direkt einfügen", isOn: cfg.pasteDirectly)
                    Toggle("#Kürzel in jeder App sofort ersetzen", isOn: cfg.expandAbbreviations)
                }
            }
            card {
                HStack { Text("Bildschirmfoto aufnehmen"); Spacer(); HotKeyRecorder(combo: cfg.screenshot.hotKey, controller: controller) }
            }
        }
    }

    private var shelf: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Ablage für Dateien", "Ein Zwischenparkplatz für Dateien: ablegen, Ordner oder App wechseln, dann ans Ziel ziehen. Alles Weitere unter Einstellungen → Ablage.")
            card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("Ablage öffnen"); Spacer(); HotKeyRecorder(combo: cfg.shelf.hotKey, controller: controller) }
                    Toggle("Öffnen durch Schütteln der Maus beim Ziehen", isOn: cfg.shelf.shake)
                    Toggle("Im Finder mit ⌘X ausschneiden und ⌘V verschieben", isOn: cfg.finderCut)
                }
            }
        }
    }

    private var docks: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Deine Docks", store.config.docks.isEmpty
                  ? "Starte mit einer Kopie deines macOS-Docks, nach Themen sortiert – oder leg selbst ein Dock an."
                  : "Du hast schon \(store.config.docks.count) Docks. Anpassen kannst du sie jederzeit unter Einstellungen → Docks.")
            if store.config.docks.isEmpty || store.config.docks.contains(where: \.fromSplit) {
                card { DockSplitCard(store: store, controller: controller, openDockSettings: openDockSettings, inSetup: true) }
            } else {
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(store.config.docks) { dock in
                            HStack {
                                Image(systemName: dock.kind.symbol).foregroundStyle(.secondary).frame(width: 20)
                                Text(dock.name)
                                Spacer()
                                Text(dock.kind.title).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var permissions: some View {
        let needs = accessibilityNeeds
        return VStack(alignment: .leading, spacing: 14) {
            title("Berechtigungen", "Nimble fragt nur, was deine Auswahl braucht. Klick auf „Erlauben …“, schalte Nimble in der Liste ein und komm hierher zurück – der Haken erscheint von selbst.")
            permissionRow(
                name: "Bedienungshilfen",
                text: needs.isEmpty ? "Wird für deine Auswahl gerade nicht gebraucht." : "Für: \(needs.joined(separator: ", ")).",
                granted: state.accessibility,
                optional: needs.isEmpty
            ) {
                BadgeMonitor.requestPermission()
                BadgeMonitor.openPrivacySettings()
            }
            if store.config.modules.clipboard {
                permissionRow(
                    name: "Bildschirmaufnahme",
                    text: "Für Bildschirmfotos mit Nimble. Ohne sie zeigt ein Bildschirmfoto nur den Schreibtisch.",
                    granted: state.screen,
                    optional: store.config.clipboard.screenshot.hotKey == nil
                ) {
                    ScreenCapture.requestPermission()
                    ScreenCapture.openPrivacySettings()
                }
            }
            Text("Nach einer Neuinstallation fragt macOS erneut – das ist normal. Ein alter Eintrag „Dost“ in der Liste kann gelöscht werden.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Fertig", "Nimble wohnt oben in der Menüleiste – das Zeichen mit den drei Punkten."
                  + (store.config.modules.shelf ? " Liegen Dateien in der Ablage, leuchtet der große Punkt orange." : ""))
            card {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Beim Anmelden starten", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                    Toggle("Automatisch nach Updates suchen", isOn: $updates.automatic)
                    Text("Einmal am Tag fragt Nimble bei GitHub nach einer neuen Version – ohne Daten über dich oder deinen Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                    if Migration.oldAppInstalled {
                        Toggle("Alte App „Dost“ in den Papierkorb legen", isOn: $state.trashOldApp)
                        Text("Nimble ersetzt Dost. Die alten Daten bleiben unberührt in ~/Library/Application Support/Dost.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button("Anleitung öffnen") { finish(); Guide.open() }
                .buttonStyle(.link)
        }
    }

    // MARK: Leiste unten

    private var footer: some View {
        HStack(spacing: 12) {
            if state.step != .done {
                Button("Überspringen") { finish() }
                    .buttonStyle(.link)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, _ in
                    Circle()
                        .fill(i == index ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 7, height: 7)
                }
            }
            Spacer()
            if index > 0 {
                Button("Zurück") { state.step = steps[index - 1] }
            }
            if state.step == .done {
                Button("Los geht’s") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            } else {
                Button(state.step == .welcome ? "Einrichten" : "Weiter") {
                    state.step = steps[min(index + 1, steps.count - 1)]
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func finish() {
        store.config.setupDone = true
        if state.trashOldApp && Migration.oldAppInstalled { Migration.trashOldApp() }
        onDone()
    }

    // MARK: Bausteine

    private var accessibilityNeeds: [String] {
        let c = store.config
        var list: [String] = []
        if c.modules.clipboard {
            if c.clipboard.pasteDirectly { list.append("direkt einfügen") }
            if c.clipboard.expandAbbreviations { list.append("#Kürzel") }
            if !c.clipboard.appJumps.isEmpty { list.append("App-Sprünge") }
        }
        if c.modules.shelf && c.clipboard.finderCut { list.append("⌘X im Finder") }
        if c.modules.macros { list.append("Makros") }
        if c.modules.docks && c.showBadges { list.append("Hinweis-Punkte in Docks") }
        return list
    }

    private func title(_ head: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(head).font(.title.bold())
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    private func card<C: View>(color: Color = .primary, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.opacity(color == .primary ? 0.05 : 0.10)))
    }

    private func permissionRow(name: String, text: String, granted: Bool, optional: Bool,
                               request: @escaping @MainActor () -> Void) -> some View {
        card(color: granted ? .green : (optional ? .primary : .orange)) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: granted ? "checkmark.seal.fill" : (optional ? "circle.dashed" : "hand.raised.fill"))
                    .font(.system(size: 20))
                    .foregroundStyle(granted ? Color.green : (optional ? Color.secondary : Color.orange))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(granted ? "\(name) – erlaubt" : name).font(.headline)
                    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                if !granted {
                    Button("Erlauben …") { request() }
                }
            }
        }
    }
}
