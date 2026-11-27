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
                   text: "Verlauf für Texte und Bilder, angeheftete Einträge mit ⌘1–0 und #Kürzel für Textbausteine. Öffnen mit ⌃⌥V oder STRG antippen."),
        ModuleInfo(id: "system", title: "Systemwerte", symbol: "gauge.with.dots.needle.33percent",
                   text: "CPU, GPU, RAM, Festplatte und Akku in der Menüleiste, als Kachel auf dem Schreibtisch und in der Systemkonsole."),
        ModuleInfo(id: "motion", title: "Bewegung", symbol: "computermouse",
                   text: "Zählt Klicks, Scrollen, Mausweg und Tastenanschläge – nur die Anzahl, nie den Inhalt – mit Tages- und Wochenstatistik.")
    ]
}

extension ModulesConfig {
    func isOn(_ id: String) -> Bool {
        switch id {
        case "docks": return docks
        case "clipboard": return clipboard
        case "system": return system
        default: return motion
        }
    }

    mutating func set(_ id: String, _ on: Bool) {
        switch id {
        case "docks": docks = on
        case "clipboard": clipboard = on
        case "system": system = on
        default: motion = on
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
    @ObservedObject private var sel = SettingsSelection.shared

    var body: some View {
        Form {
            Section {
                ForEach(ModuleCatalog.all) { ModuleToggleRow(store: store, info: $0) }
            } header: {
                Text("Module")
            } footer: {
                Text("Ausgeschaltete Module laufen gar nicht – kein Fenster, kein Kürzel, keine Rechenzeit. Deine Einstellungen bleiben erhalten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if store.config.modules.docks {
                Section {
                    DockSplitCard(store: store, controller: controller) { sel.tab = .docks }
                        .padding(.vertical, 4)
                } header: {
                    Text("macOS-Dock aufteilen")
                }
            }

            Section {
                HStack {
                    Button("Einstellungen sichern …") { SettingsTransfer.export() }
                    Button("Einstellungen laden …") { SettingsTransfer.import(controller: controller) }
                }
            } header: {
                Text("Sichern & Übertragen")
            } footer: {
                Text("Speichert Docks mit Position und Design, Kürzel, Module und Textbausteine in einer Datei – für einen neuen Mac oder eine Neuinstallation. Der Verlauf der Zwischenablage bleibt privat und wird nicht gesichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Alles zurücksetzen …", role: .destructive) { SettingsTransfer.resetAll(controller: controller) }
            } header: {
                Text("Zurücksetzen")
            } footer: {
                Text("Entfernt alle Docks und setzt Design, Kürzel und Module auf Anfang. Textbausteine, Verlauf und Bewegungs-Statistik bleiben.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
    /// Im Willkommensfenster gibt es zusätzlich „Selbst anlegen“
    var offerOwnDock = false

    private var split: [DockConfig] { store.config.docks.filter(\.fromSplit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if split.isEmpty {
                HStack {
                    Button("macOS-Dock aufteilen") { SettingsTransfer.splitMacDock(controller: controller) }
                        .buttonStyle(.borderedProminent)
                    if offerOwnDock {
                        Button("Selbst ein Dock anlegen") {
                            SettingsSelection.shared.id = store.addNewDock()
                            openDockSettings()
                        }
                    }
                }
                Text("Dost verteilt die Apps aus deinem macOS-Dock auf Docks nach Themen – Browser, Kommunikation, Arbeit, KI, Medien, System. Jedes Dock zeigt eine andere Art (Leiste, Knopf zum Aufklappen, Kreis an der Maus …), damit du siehst, was möglich ist. Dein macOS-Dock bleibt unverändert, die Docks sind nur eine Kopie.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("\(split.count) Docks angelegt: \(split.map(\.name).joined(separator: ", "))",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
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

// MARK: - Willkommensfenster

struct WelcomeView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    let openDockSettings: @MainActor () -> Void
    let onDone: @MainActor () -> Void
    @StateObject private var permission = PermissionState()

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().frame(width: 64, height: 64)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Willkommen bei Dost").font(.largeTitle.bold())
                    Text("Dock your Stuff").font(.title3).foregroundStyle(.secondary)
                }
            }
            Text("Wähle aus, was Dost für dich tun soll. Du kannst das jederzeit in den Einstellungen unter „Allgemein“ ändern.")
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                ForEach(ModuleCatalog.all) { info in
                    ModuleToggleRow(store: store, info: info)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.05)))
                }
            }
            if store.config.modules.docks {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Deine Docks").font(.headline)
                    DockSplitCard(store: store, controller: controller, openDockSettings: openDockSettings, offerOwnDock: true)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08)))
            }
            permissionBox
            HStack {
                Text("Dost wohnt oben in der Menüleiste.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Los geht’s") { onDone() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(28)
        }
        // Passt auch auf kleine Bildschirme: höchstens so hoch wie der freie Platz, Rest scrollt
        .frame(width: 600, height: min(940, (NSScreen.main?.visibleFrame.height ?? 900) - 80))
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            permission.refresh()
        }
    }

    /// Hinweis auf „Bedienungshilfen“ – nötig für Einfügen, #Kürzel, Hinweis-Punkte und Tastenzähler
    private var permissionBox: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: permission.granted ? "checkmark.seal.fill" : "hand.raised.fill")
                .font(.system(size: 20))
                .foregroundStyle(permission.granted ? Color.green : Color.orange)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(permission.granted ? "Bedienungshilfen erlaubt" : "Noch ein Schritt: „Bedienungshilfen“ erlauben")
                    .font(.headline)
                if !permission.granted {
                    Text("Damit Dost Einträge direkt einfügen, #Kürzel ersetzen und Hinweis-Punkte zeigen kann. Klicke auf „Erlauben …“, schalte in der Liste „Dost“ ein und komm hierher zurück.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            if !permission.granted {
                Button("Erlauben …") {
                    BadgeMonitor.requestPermission()
                    BadgeMonitor.openPrivacySettings()
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill((permission.granted ? Color.green : Color.orange).opacity(0.08)))
    }
}
