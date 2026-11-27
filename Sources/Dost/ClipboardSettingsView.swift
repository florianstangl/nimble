import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class SnippetSelection: ObservableObject {
    @Published var id: UUID?
}

// MARK: - Reiter „Zwischenablage“

struct ClipboardSettingsView: View {
    @ObservedObject var store: DockStore
    @ObservedObject var clips: ClipboardStore
    let controller: DockController
    @StateObject private var sel = SnippetSelection()
    @StateObject private var permission = PermissionState()

    var body: some View {
        HSplitView {
            snippetList
                .frame(minWidth: 220, idealWidth: 240, maxWidth: 300)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let id = sel.id, clips.pinned.contains(where: { $0.id == id }) {
                        SnippetEditor(clips: clips, id: id)
                        Divider()
                    }
                    options
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            clips.loadIfNeeded()
            permission.refresh()
            if sel.id == nil { sel.id = clips.pinned.first?.id }
        }
    }

    private var snippetList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Angeheftet & Textbausteine")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 10)
            List(selection: $sel.id) {
                ForEach(Array(clips.pinned.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 6) {
                        Text(index < 10 ? "⌘\((index + 1) % 10)" : " ")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 26, alignment: .leading)
                        Text(item.preview).lineLimit(1)
                        Spacer()
                        if !item.abbreviation.isEmpty {
                            Text(item.abbreviation).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .tag(item.id)
                }
            }
            HStack(spacing: 4) {
                Button { sel.id = clips.addSnippet() } label: { Image(systemName: "plus") }
                    .help("Neuer Textbaustein")
                Button {
                    if let id = sel.id { clips.delete(id); sel.id = clips.pinned.first?.id }
                } label: { Image(systemName: "minus") }
                    .disabled(sel.id == nil)
                    .help("Entfernen")
                Spacer()
                Button { if let id = sel.id { clips.movePinned(id, by: -1) } } label: { Image(systemName: "arrow.up") }
                    .disabled(sel.id == nil)
                Button { if let id = sel.id { clips.movePinned(id, by: 1) } } label: { Image(systemName: "arrow.down") }
                    .disabled(sel.id == nil)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Öffnen").font(.headline)
            HStack {
                Text("Kürzel")
                HotKeyRecorder(combo: $store.config.clipboard.hotKey, controller: controller)
            }
            Toggle("Auch durch kurzes Antippen von STRG (⌃) öffnen", isOn: $store.config.clipboard.controlTap)

            Text("Einfügen").font(.headline).padding(.top, 6)
            Toggle("Ausgewählten Eintrag direkt in die vorherige App einfügen", isOn: $store.config.clipboard.pasteDirectly)
            Toggle("#Kürzel in jeder App sofort durch den Text ersetzen", isOn: $store.config.clipboard.expandAbbreviations)
            if !permission.granted && (store.config.clipboard.pasteDirectly || store.config.clipboard.expandAbbreviations) {
                Text("Dafür braucht Dost die Berechtigung „Bedienungshilfen“. Ohne sie wird nur kopiert, und du fügst mit ⌘V selbst ein.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                HStack {
                    Button("Erlauben …") {
                        BadgeMonitor.requestPermission()
                        BadgeMonitor.openPrivacySettings()
                    }
                    Button("Prüfen") { permission.refresh() }
                }
                .controlSize(.small)
            }

            Text("Verlauf").font(.headline).padding(.top, 6)
            SliderRow(title: "Einträge merken", value: $store.config.clipboard.historyLimit, range: 20...1000, step: 10)
            Toggle("Bilder und Bildschirmfotos aufnehmen", isOn: $store.config.clipboard.keepImages)
            SliderRow(title: "Texte behalten (Tage)", value: $store.config.clipboard.textRetentionDays, range: 1...90, step: 1)
            if store.config.clipboard.keepImages {
                SliderRow(title: "Bilder behalten (Stunden)", value: $store.config.clipboard.imageRetentionHours, range: 1...168, step: 1)
            }
            Text("Ältere Einträge löscht Dost automatisch. Angeheftetes bleibt immer.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Passwörter aus Passwortmanagern (als „vertraulich“ markiert) und Dateien aus dem Finder werden nie gespeichert. Alles bleibt lokal auf deinem Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ExcludedAppsEditor(store: store)
            Button("Verlauf leeren …", role: .destructive) {
                let alert = NSAlert()
                alert.messageText = "Verlauf leeren?"
                alert.informativeText = "Alle nicht angehefteten Einträge werden gelöscht. Angeheftete Einträge und Textbausteine bleiben."
                alert.addButton(withTitle: "Leeren")
                alert.addButton(withTitle: "Abbrechen")
                if alert.runModal() == .alertFirstButtonReturn { clips.clearHistory() }
            }
        }
    }
}

// MARK: - Apps, deren Kopien nie im Verlauf landen

struct ExcludedAppsEditor: View {
    @ObservedObject var store: DockStore

    var body: some View {
        // Nicht installierte Apps (z. B. voreingetragene Passwortmanager) bleiben in der Liste, werden aber nicht gezeigt
        let installed = store.config.clipboard.excludedApps.filter { Self.appURL($0) != nil }
        VStack(alignment: .leading, spacing: 6) {
            Text("Nie aufzeichnen").font(.headline).padding(.top, 6)
            Text("Was du in diesen Apps kopierst, landet nicht im Verlauf. Bekannte Passwortmanager sind schon eingetragen.")
                .font(.caption)
                .foregroundStyle(.secondary)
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

struct SnippetEditor: View {
    @ObservedObject var clips: ClipboardStore
    let id: UUID

    private func binding<T>(_ key: WritableKeyPath<ClipItem, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { clips.pinned.first { $0.id == id }?[keyPath: key] ?? fallback },
            set: { newValue in
                guard var item = clips.pinned.first(where: { $0.id == id }) else { return }
                item[keyPath: key] = newValue
                clips.updatePinned(item)
            }
        )
    }

    var body: some View {
        let item = clips.pinned.first { $0.id == id }
        VStack(alignment: .leading, spacing: 10) {
            Text("Eintrag bearbeiten").font(.headline)
            TextField("Titel (optional)", text: binding(\.title, fallback: ""))
            HStack {
                TextField("#kürzel (optional)", text: Binding(
                    get: { clips.pinned.first { $0.id == id }?.abbreviation ?? "" },
                    set: { raw in
                        guard var item = clips.pinned.first(where: { $0.id == id }) else { return }
                        item.abbreviation = ClipItem.normalizeAbbreviation(raw)
                        clips.updatePinned(item)
                    }
                ))
                .frame(maxWidth: 200)
                Text("Tippst du das Kürzel irgendwo, wird es durch den Text ersetzt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item?.kind == .image, let item, let image = clips.image(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                TextEditor(text: binding(\.text, fallback: ""))
                    .font(.body)
                    .frame(minHeight: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            }
        }
    }
}
