import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class MacroSelection: ObservableObject {
    static let shared = MacroSelection()
    @Published var id: UUID?
    @Published var trusted = AXIsProcessTrusted()
}

/// Reiter „Makros“: Liste links, gewähltes Makro rechts
struct MacroSettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController
    @ObservedObject private var sel = MacroSelection.shared

    private var selected: Macro? {
        store.config.macros.first { $0.id == sel.id } ?? store.config.macros.first
    }

    var body: some View {
        Group {
            if store.config.macros.isEmpty { start } else { editor }
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            let now = AXIsProcessTrusted()
            if now != sel.trusted { sel.trusted = now }
        }
    }

    // MARK: Noch kein Makro

    private var start: some View {
        VStack(spacing: 18) {
            Image(systemName: "wand.and.stars").font(.system(size: 34)).foregroundStyle(Color.accentColor)
            VStack(spacing: 6) {
                Text("Mehrere Schritte, ein Kürzel").font(.title2.bold())
                Text("Ein Makro öffnet zum Beispiel einen Slack-Channel und schreibt deinen Text mit dem kopierten Link hinein. Abschicken musst du immer selbst.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            HStack(spacing: 14) {
                templateCard("Nachricht in Slack vorbereiten", "Channel, Erwähnung und Text angeben – fertig.",
                             symbol: "bubble.left.and.text.bubble.right") { addSlack() }
                templateCard("Leeres Makro", "Schritte selbst zusammenstellen, für jede App.",
                             symbol: "list.number") { addEmpty() }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func templateCard(_ title: String, _ text: String, symbol: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Color.accentColor)
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 240, height: 140, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Liste und Einzelheiten

    private var editor: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: Binding(get: { selected?.id }, set: { sel.id = $0 })) {
                    ForEach(store.config.macros) { macro in
                        HStack {
                            Image(systemName: macro.slack != nil ? "bubble.left.and.text.bubble.right" : "list.number")
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(macro.displayName).lineLimit(1)
                            Spacer()
                            if let combo = macro.hotKey {
                                Text(combo.display).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .tag(macro.id)
                    }
                    .onMove { store.config.macros.move(fromOffsets: $0, toOffset: $1) }
                }
                Divider()
                HStack(spacing: 4) {
                    Menu {
                        Button("Nachricht in Slack vorbereiten") { addSlack() }
                        Button("Leeres Makro") { addEmpty() }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Neues Makro")
                    Button { removeSelected() } label: { Image(systemName: "minus") }
                        .help("Ausgewähltes Makro löschen")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(minWidth: 200, idealWidth: 230, maxWidth: 280)

            Group {
                if let macro = selected {
                    MacroDetailView(macro: binding(for: macro), store: store, controller: controller, trusted: sel.trusted)
                        .id(macro.id)
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func binding(for macro: Macro) -> Binding<Macro> {
        Binding(
            get: { store.config.macros.first { $0.id == macro.id } ?? macro },
            set: { store.config.updateMacro($0) }
        )
    }

    private func addSlack() { add(Macro(name: "Slack-Nachricht", slack: SlackMessage())) }
    private func addEmpty() { add(Macro(name: "Neues Makro")) }

    private func add(_ macro: Macro) {
        store.config.macros.append(macro)
        sel.id = macro.id
    }

    private func removeSelected() {
        guard let macro = selected else { return }
        let alert = NSAlert()
        alert.messageText = "Makro „\(macro.displayName)“ löschen?"
        alert.informativeText = (store.config.docksWithMacro(macro.id).isEmpty ? "" : "Auch seine Kachel im Dock verschwindet. ")
            + "Das lässt sich nicht rückgängig machen."
        alert.addButton(withTitle: "Löschen")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.config.removeMacro(macro.id)
        sel.id = store.config.macros.first?.id
    }
}

struct MacroDetailView: View {
    @Binding var macro: Macro
    @ObservedObject var store: DockStore
    let controller: DockController
    let trusted: Bool

    private var conflict: String? {
        macro.hotKey.flatMap { store.config.hotKeyOwner(of: $0, excluding: macro.id) }
    }

    var body: some View {
        Form {
            if macro.needsAccessibility && !trusted {
                Section {
                    HStack {
                        Label("Zum Tippen und Einfügen braucht Nimble die Freigabe „Bedienungshilfen“.", systemImage: "hand.raised.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Erlauben …") {
                            BadgeMonitor.requestPermission()
                            BadgeMonitor.openPrivacySettings()
                        }
                    }
                }
            }
            Section {
                TextField("Name", text: $macro.name)
                LabeledContent("Tastenkürzel") { HotKeyRecorder(combo: $macro.hotKey, controller: controller) }
                if let conflict {
                    Hint("Dieses Kürzel gehört schon zu „\(conflict)“. Wähl ein anderes.", color: .orange)
                }
            }

            if store.config.modules.docks && !store.config.docks.isEmpty {
                Section {
                    LabeledContent("Kachel im Dock") {
                        HStack {
                            let used = store.config.docksWithMacro(macro.id)
                            if !used.isEmpty { Text(used.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1) }
                            Menu("Hinzufügen") {
                                ForEach(store.config.docks) { dock in
                                    Button(dock.name) { controller.add(macro: macro, to: dock.id) }
                                        .disabled(used.contains { $0.id == dock.id })
                                }
                            }
                            .fixedSize()
                        }
                    }
                } footer: {
                    Hint("Ein Klick auf die Kachel startet das Makro. Symbol und Farbe änderst du per Rechtsklick auf die Kachel.")
                }
            }

            if macro.slack != nil { slackForm } else { stepList }

            Section {
                HStack {
                    Button("Makro testen") { MacroController.shared.start(macro.id) }
                        .disabled(macro.problem != nil)
                    Spacer()
                    if let problem = macro.problem {
                        Text(problem).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Hint("Ein Makro schickt nie etwas ab – die Return-Taste drückst du selbst. Ein zweiter Druck auf das Kürzel bricht es ab.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Slack-Vorlage

    private var slack: Binding<SlackMessage> {
        Binding(get: { macro.slack ?? SlackMessage() }, set: { macro.slack = $0 })
    }

    @ViewBuilder
    private var slackForm: some View {
        Section {
            TextField("Link zum Channel", text: slack.channelLink, prompt: Text("https://app.slack.com/client/T…/C…"))
            switch slack.wrappedValue.channel {
            case .ok:
                Label("Channel erkannt", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            case .teamMissing:
                Hint("In diesem Link fehlt der Workspace. Öffne app.slack.com im Browser, klick den Channel an und kopier die Adresse oben aus dem Browser.", color: .orange)
            case .invalid:
                Hint("Das ist kein Link zu einem Slack-Channel.", color: .orange)
            case .empty:
                Hint("Öffne app.slack.com im Browser, klick den Channel an und kopier die Adresse oben aus dem Browser.")
            }
            TextField("Erwähnen (optional)", text: slack.mention, prompt: Text("@name"))
        } header: {
            Text("Wohin?")
        }
        Section {
            TextEditor(text: slack.text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64)
            PlaceholderButton(text: slack.text)
            TextField("Kopierter Text muss enthalten", text: slack.mustContain, prompt: Text("optional, z. B. frontapp.com"))
        } header: {
            Text("Nachricht")
        } footer: {
            Hint("\(MacroText.placeholder) wird durch das ersetzt, was du zuletzt kopiert hast.",
                 more: "Mit „Kopierter Text muss enthalten“ verhinderst du, dass versehentlich etwas anderes im Channel landet: Das Makro läuft nur, wenn die Zwischenablage diesen Text enthält, zum Beispiel einen Teil der Webadresse.")
        }
        Section {
            SliderRow(title: "Wartezeit für Slack", value: slack.wait, range: 0.5...5, unit: " s", decimals: 1)
            Button("Schritte anpassen …") { detach() }
        } footer: {
            Hint("Landet der Text im falschen Channel, gib Slack mehr Zeit.")
        }
    }

    private func detach() {
        let alert = NSAlert()
        alert.messageText = "Einzelne Schritte anpassen?"
        alert.informativeText = "Aus der Vorlage wird eine Liste von Schritten, die du frei ändern kannst. Das einfache Formular gibt es für dieses Makro danach nicht mehr."
        alert.addButton(withTitle: "Schritte anpassen")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var new = macro
        new.ownSteps = new.steps
        new.slack = nil
        macro = new
    }

    // MARK: Eigene Schritte

    private var stepList: some View {
        Section {
            if macro.ownSteps.isEmpty {
                Text("Noch keine Schritte.").foregroundStyle(.secondary)
            }
            ForEach(Array(macro.ownSteps.enumerated()), id: \.element.id) { i, step in
                MacroStepRow(step: binding(for: step), number: i + 1,
                             isFirst: i == 0, isLast: i == macro.ownSteps.count - 1,
                             move: { move(step.id, by: $0) },
                             remove: { macro.ownSteps.removeAll { $0.id == step.id } })
            }
            Menu("Schritt hinzufügen") {
                ForEach(MacroStep.Kind.allCases.filter { $0 != .unknown }, id: \.self) { kind in
                    Button { macro.ownSteps.append(MacroStep(kind)) } label: { Label(kind.title, systemImage: kind.symbol) }
                }
            }
            .fixedSize()
        } header: {
            Text("Schritte")
        } footer: {
            Hint("Die Schritte laufen von oben nach unten.",
                 more: "Nach „Link öffnen“ oder „App öffnen“ am besten „Warten, bis App vorne ist“ und eine kurze Pause einsetzen. Kommt unterwegs eine andere App nach vorn, bricht Nimble ab, damit kein Text am falschen Ort landet. Apple-Kurzbefehle startest du mit dem Link shortcuts://run-shortcut?name=NAME.")
        }
    }

    private func binding(for step: MacroStep) -> Binding<MacroStep> {
        Binding(
            get: { macro.ownSteps.first { $0.id == step.id } ?? step },
            set: { new in if let i = macro.ownSteps.firstIndex(where: { $0.id == step.id }) { macro.ownSteps[i] = new } }
        )
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = macro.ownSteps.firstIndex(where: { $0.id == id }), macro.ownSteps.indices.contains(i + offset) else { return }
        macro.ownSteps.swapAt(i, i + offset)
    }
}

/// Hängt den Platzhalter an den Text an
private struct PlaceholderButton: View {
    @Binding var text: String

    var body: some View {
        Button { text += (text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + MacroText.placeholder } label: {
            Label("Kopierten Text einsetzen", systemImage: "doc.on.clipboard")
        }
        .controlSize(.small)
        .disabled(text.contains(MacroText.placeholder))
    }
}

private struct MacroStepRow: View {
    @Binding var step: MacroStep
    let number: Int
    let isFirst: Bool
    let isLast: Bool
    let move: @MainActor (Int) -> Void
    let remove: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 16)
                Image(systemName: step.kind.symbol).foregroundStyle(Color.accentColor).frame(width: 20)
                Text(step.kind.title)
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }.disabled(isFirst).help("Nach oben")
                Button { move(1) } label: { Image(systemName: "chevron.down") }.disabled(isLast).help("Nach unten")
                Button { remove() } label: { Image(systemName: "trash") }.help("Schritt entfernen")
            }
            .buttonStyle(.borderless)
            detail.padding(.leading, 52)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var detail: some View {
        switch step.kind {
        case .checkClipboard:
            field("Muss enthalten (leer = irgendein Text)")
        case .openLink:
            field("https://…")
        case .typeText:
            field("Text")
            Hint("Tippt Zeichen für Zeichen – nötig, wenn eine App beim Tippen etwas vorschlagen soll (z. B. @name).")
        case .pasteText:
            TextEditor(text: $step.text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 54)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            PlaceholderButton(text: $step.text)
        case .openApp, .waitForApp:
            appMenu
        case .focusField:
            Hint("Setzt den Cursor ins Eingabefeld der vorderen App. Gibt es mehrere, nimmt Nimble das linke untere – in Slack also den Channel, nicht den Thread.")
        case .pause:
            SliderRow(title: "Dauer", value: $step.seconds, range: 0.1...10, unit: " s", decimals: 1)
        case .pressKey:
            Picker("Taste", selection: $step.key) {
                ForEach(MacroStep.Key.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        case .unknown:
            Hint("Dieser Schritt stammt aus einer neueren Nimble-Version. Bitte aktualisieren oder entfernen.", color: .orange)
        }
    }

    private func field(_ prompt: String) -> some View {
        TextField("", text: $step.text, prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder)
    }

    private var appMenu: some View {
        Menu(step.bundleID.isEmpty ? "App wählen" : step.appName) {
            ForEach(AppJumper.runningApps()) { app in
                Button(app.name) { step.bundleID = app.bundleID; step.appName = app.name }
            }
            Divider()
            Button("Andere App …") { chooseApp() }
        }
        .fixedSize()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Auswählen"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        step.bundleID = id
        step.appName = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

extension MacroStep.Kind {
    var title: String {
        switch self {
        case .checkClipboard: "Zwischenablage prüfen"
        case .openLink: "Link öffnen"
        case .openApp: "App öffnen"
        case .waitForApp: "Warten, bis App vorne ist"
        case .focusField: "Eingabefeld ansteuern"
        case .pause: "Pause"
        case .typeText: "Text tippen"
        case .pasteText: "Text einfügen"
        case .pressKey: "Taste drücken"
        case .unknown: "Unbekannter Schritt"
        }
    }

    var symbol: String {
        switch self {
        case .checkClipboard: "checkmark.shield"
        case .openLink: "link"
        case .openApp: "app.badge"
        case .waitForApp: "hourglass"
        case .focusField: "character.cursor.ibeam"
        case .pause: "pause.circle"
        case .typeText: "keyboard"
        case .pasteText: "doc.on.clipboard"
        case .pressKey: "command"
        case .unknown: "questionmark.circle"
        }
    }
}
