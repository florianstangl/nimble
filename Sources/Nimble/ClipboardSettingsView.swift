import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Reiter „Zwischenablage“

/// Kurze Erklärung unter einer Einstellung
struct Hint: View {
    let text: String
    var color: Color = .secondary
    /// Weitere Erklärung hinter einem kleinen „?“ – der Hinweis selbst bleibt ein Satz
    var more: String?
    init(_ text: String, color: Color = .secondary, more: String? = nil) { self.text = text; self.color = color; self.more = more }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text).font(.caption).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                // Abschnitts-Fußzeilen sind auf macOS rechtsbündig – ohne das springt die zweite Zeile nach rechts
                .multilineTextAlignment(.leading)
            if let more { MoreButton(text: more) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Kleines „?“, das beim Klick die ausführliche Erklärung zeigt
struct MoreButton: View {
    let text: String
    @StateObject private var open = Flag()

    var body: some View {
        Button { open.on.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.caption)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Mehr dazu")
        .popover(isPresented: $open.on, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(14)
        }
    }
}

/// Ein-/Aus-Zustand für Ansichten (statt @State, siehe Hinweis in SettingsView.swift)
final class Flag: ObservableObject {
    @Published var on = false
}

/// Ein Hinweis oben im Reiter, wenn eine gewählte Funktion „Bedienungshilfen“ braucht – statt an jeder Stelle
struct AccessibilityBanner: View {
    let features: [String]
    @ObservedObject var permission: PermissionState

    var body: some View {
        if !features.isEmpty && !permission.granted {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Berechtigung „Bedienungshilfen“ fehlt").font(.headline)
                        Hint("Nötig für: \(features.joined(separator: ", ")).")
                    }
                    Spacer()
                    Button("Erlauben …") {
                        BadgeMonitor.requestPermission()
                        BadgeMonitor.openPrivacySettings()
                    }
                }
            }
        }
    }
}

/// Nur Einstellungen. Textbausteine legt man direkt im Fenster der Zwischenablage an und bearbeitet sie dort.
struct ClipboardSettingsView: View {
    @ObservedObject var store: DockStore
    @ObservedObject var clips: ClipboardStore
    let controller: DockController
    @StateObject private var permission = PermissionState()

    private var cfg: Binding<ClipboardConfig> { $store.config.clipboard }

    private var needsAccess: [String] {
        var list: [String] = []
        if store.config.clipboard.doubleTapKey != nil { list.append("Doppeltipp") }
        if store.config.clipboard.pasteDirectly { list.append("direkt einfügen") }
        if store.config.clipboard.expandAbbreviations { list.append("#Kürzel ersetzen") }
        if store.config.clipboard.appJumps.contains(where: { $0.hotKey?.mouseButton != nil }) { list.append("Kürzel mit Maustaste") }
        return list
    }

    var body: some View {
        Form {
            AccessibilityBanner(features: needsAccess, permission: permission)

            Section {
                LabeledContent("Kürzel") { HotKeyRecorder(combo: cfg.hotKey, controller: controller) }
                DoubleTapPicker(key: cfg.doubleTapKey)
            } header: { Text("Öffnen") } footer: {
                Hint("Doppeltipp: die Taste zweimal schnell hintereinander, allein.", more: "Strg + C oder andere Tastenkombinationen zählen nicht. Bei einem Buchstaben werden die beiden getippten Zeichen in einem Textfeld wieder gelöscht. Der Doppeltipp braucht die Berechtigung „Bedienungshilfen“.")
            }

            Section {
                Toggle("Ausgewählten Eintrag direkt in die vorherige App einfügen", isOn: cfg.pasteDirectly)
                Toggle("#Kürzel in jeder App sofort durch den Text ersetzen", isOn: cfg.expandAbbreviations)
            } header: { Text("Einfügen") } footer: {
                Hint("Ohne „Bedienungshilfen“ wird nur kopiert, und du fügst mit ⌘V selbst ein.")
            }

            Section {
                Picker("Seiten", selection: cfg.pinPages) {
                    Text("5").tag(5)
                    Text("10").tag(10)
                }
                .pickerStyle(.segmented)
                if store.config.clipboard.pinPages < 10, clips.pinned.contains(where: { $0.page >= store.config.clipboard.pinPages }) {
                    Hint("Auf den Seiten 6 bis 10 liegen noch Pins. Sie bleiben gespeichert, ihre #Kürzel funktionieren weiter.", color: .orange)
                }
                Toggle("Spalte „Kürzel“ auch als Kachel am Bildschirmrand", isOn: cfg.shortcutTile)
                HStack {
                    Button("Pins exportieren …") { PinTransfer.export() }
                    Button("Pins importieren …") { PinTransfer.import() }
                }
            } header: { Text("Pinnwand") } footer: {
                Hint("Jede Seite hat 10 Plätze (⌘1 … ⌘0).", more: "Pins und #Kürzel legst du direkt im Fenster der Zwischenablage an. Export und Import enthalten nur die Pins – zum Sichern oder Teilen, nie den Verlauf.")
            }

            Section {
                Stepper("Einträge merken: \(Int(store.config.clipboard.historyLimit))", value: cfg.historyLimit, in: 20...1000, step: 10)
                Stepper("Texte behalten: \(Int(store.config.clipboard.textRetentionDays)) Tage", value: cfg.textRetentionDays, in: 1...90)
                Toggle("Bilder aufnehmen", isOn: cfg.keepImages)
                if store.config.clipboard.keepImages {
                    Stepper("Bilder behalten: \(Int(store.config.clipboard.imageRetentionHours)) Std.", value: cfg.imageRetentionHours, in: 1...168)
                }
                Button("Verlauf leeren …", role: .destructive) {
                    let alert = NSAlert()
                    alert.messageText = "Verlauf leeren?"
                    alert.informativeText = "Alle nicht angehefteten Einträge werden gelöscht. Pins bleiben."
                    alert.addButton(withTitle: "Leeren")
                    alert.addButton(withTitle: "Abbrechen")
                    if alert.runModal() == .alertFirstButtonReturn { clips.clearHistory() }
                }
            } header: { Text("Verlauf") } footer: {
                Hint("Ältere Einträge löscht Nimble automatisch, Pins bleiben immer.", more: "Passwörter (von Apps als „vertraulich“ markiert) und Dateien werden nie gespeichert. Alles bleibt auf deinem Mac, nichts geht ins Netz.")
            }

            Section {
                ExcludedAppsEditor(store: store)
            } header: { Text("Nie aufzeichnen") } footer: {
                Hint("Was du in diesen Apps kopierst, landet nicht im Verlauf. Bekannte Passwortmanager sind schon eingetragen.")
            }

            Section {
                LabeledContent("Kürzel") { HotKeyRecorder(combo: cfg.screenshot.hotKey, controller: controller) }
                Toggle("Bildschirm beim Auswählen einfrieren", isOn: cfg.screenshot.freeze)
                    .help("Nimble hält den Bildschirm im Moment des Kürzels fest – offene Menüs, Hover-Effekte und laufende Videos bleiben stehen, während du den Bereich wählst.")
                Toggle("Danach im Bearbeitungsfenster öffnen", isOn: cfg.screenshot.openEditor)
                Toggle("Bildschirmfotos von macOS (⌘⇧3/4/5) übernehmen", isOn: cfg.screenshot.parkSystemScreenshots)
                if !ScreenCapture.hasPermission {
                    HStack {
                        Hint("Braucht die Freigabe „Bildschirmaufnahme“, sonst zeigt das Bild nur den Schreibtisch.", color: .orange)
                        Spacer()
                        Button("Freigabe öffnen …") {
                            ScreenCapture.requestPermission()
                            ScreenCapture.openPrivacySettings()
                        }
                    }
                }
            } header: { Text("Bildschirmfotos") } footer: {
                Hint("Bereich aufziehen, Leertaste nimmt ein Fenster, esc bricht ab. Das Bild landet in der Zwischenablage.")
            }

            Section("Darstellung") {
                SliderRow(title: "Schriftgröße", value: cfg.fontScale, range: 0.8...1.6, percent: true)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            clips.loadIfNeeded()
            permission.refresh()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in permission.refresh() }
    }
}

// MARK: - Reiter „Ablage“: Ablage für Dateien und Ausschneiden im Finder

struct ShelfSettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @StateObject private var permission = PermissionState()

    private var shelf: Binding<ShelfConfig> { $store.config.clipboard.shelf }

    var body: some View {
        Form {
            AccessibilityBanner(features: store.config.clipboard.finderCut ? ["Ausschneiden im Finder"] : [], permission: permission)

            Section {
                LabeledContent("Kürzel") { HotKeyRecorder(combo: shelf.hotKey, controller: controller) }
                Toggle("Durch Schütteln der Maus beim Ziehen", isOn: shelf.shake)
                Picker("Anzeige in der Menüleiste", selection: shelf.indicator) {
                    Text("Oranger Punkt am Nimble-Symbol").tag(ShelfConfig.Indicator.dot)
                    Text("Eigenes Ablage-Symbol mit Anzahl").tag(ShelfConfig.Indicator.icon)
                    Text("Keine").tag(ShelfConfig.Indicator.none)
                }
                Picker("Erscheint", selection: shelf.position) {
                    Text("Unter dem Menüleistensymbol").tag(ShelfConfig.Position.menuBar)
                    Text("An der Maus").tag(ShelfConfig.Position.mouse)
                }
                Button {
                    (NSApp.delegate as? AppDelegate)?.showShelf()
                } label: {
                    Label("Jetzt öffnen", systemImage: "tray.and.arrow.down")
                }
            } header: { Text("Öffnen") } footer: {
                Hint("Dateien ziehen und kurz die Maus schütteln – schon öffnet sich die Ablage.", more: "Die Ablage hält die Dateien, bis du sie an ihr Ziel ziehst. Der orange Punkt am Nimble-Zeichen zeigt, dass etwas darin liegt.")
            }

            Section {
                Picker("In einen Ordner ziehen", selection: shelf.dragOut) {
                    Text("Verschiebt (⌥ kopiert)").tag(ShelfConfig.DragOut.move)
                    Text("Kopiert (⌘ verschiebt)").tag(ShelfConfig.DragOut.copy)
                    Text("Wie im Finder").tag(ShelfConfig.DragOut.system)
                }
                Toggle("Abgelegte Dateien aus der Ablage nehmen", isOn: shelf.removeAfterDrop)
                Toggle("Nach dem Ablegen schließen", isOn: shelf.closeAfterDrop)
                Toggle("Beim Schließen leeren", isOn: shelf.clearOnClose)
            } header: { Text("Herausziehen") } footer: {
                Hint("Gilt für Ordner im Finder, auf dem Schreibtisch und in Docks.", more: "Andere Apps (Mail, Browser) bekommen die Datei wie gewohnt. Ohne „Abgelegte … nehmen“ kannst du eine Datei an mehrere Ziele ziehen.")
            }

            Section {
                Toggle("Dateien mit ⌘X ausschneiden und mit ⌘V verschieben", isOn: $store.config.clipboard.finderCut)
            } header: { Text("Ausschneiden im Finder") } footer: {
                Hint("Beim Umbenennen und in Textfeldern bleibt ⌘X ganz normal.")
            }
        }
        .formStyle(.grouped)
        .onAppear { permission.refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in permission.refresh() }
    }
}

// MARK: - Apps, deren Kopien nie im Verlauf landen

struct ExcludedAppsEditor: View {
    @ObservedObject var store: DockStore

    var body: some View {
        // Nicht installierte Apps (z. B. voreingetragene Passwortmanager) bleiben in der Liste, werden aber nicht gezeigt
        let installed = store.config.clipboard.excludedApps.filter { Self.appURL($0) != nil }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(installed, id: \.self) { bid in
                HStack(spacing: 8) {
                    Image(nsImage: Self.icon(bid))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(Self.name(bid))
                    Spacer()
                    Button { remove(bid) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Wieder aufzeichnen")
                }
            }
            Button("App hinzufügen …") { add() }
                .controlSize(.small)
        }
    }

    private func remove(_ bid: String) {
        store.config.clipboard.excludedApps.removeAll { $0 == bid }
    }

    private func add() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Apps auswählen, die nie aufgezeichnet werden"
        panel.prompt = "Hinzufügen"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bid = Bundle(url: url)?.bundleIdentifier,
                  !store.config.clipboard.excludedApps.contains(bid) else { continue }
            store.config.clipboard.excludedApps.append(bid)
        }
    }

    private static func appURL(_ bid: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
    }

    private static func name(_ bid: String) -> String {
        guard let url = appURL(bid) else { return bid }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func icon(_ bid: String) -> NSImage {
        guard let url = appURL(bid) else { return NSImage() }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
