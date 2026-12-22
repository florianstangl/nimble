import SwiftUI
import AppKit

/// Spalte „Kürzel“ ganz rechts im Fenster der Zwischenablage – und dieselbe Ansicht als schmale Kachel
/// am Bildschirmrand. Zeigt die App-Sprünge (anlegen, Kürzel aufnehmen, entfernen), die #Kürzel der
/// Textbausteine und die festen Kürzel von Nimble.
struct ShortcutSheetView: View {
    @ObservedObject var model: ClipPanelModel
    @ObservedObject var dockStore: DockStore
    @ObservedObject var clips: ClipboardStore
    /// true = Kachel: nur anzeigen und springen, keine Verwaltung
    let inTile: Bool
    let onJump: @MainActor (String) -> Void

    private var cfg: ClipboardConfig { dockStore.config.clipboard }
    private var scale: CGFloat { CGFloat(min(max(cfg.fontScale, 0.8), 1.6)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if inTile {
                content.padding(.bottom, 10)
            } else {
                ScrollView { content.padding(.bottom, 10) }
            }
        }
        .environment(\.clipFontScale, scale)
        .frame(width: inTile ? ClipboardController.tileWidth(cfg.fontScale) : nil)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
            Text("KÜRZEL")
            Spacer(minLength: 4)
            if !inTile {
                Menu {
                    let running = AppJumper.runningApps()
                    if running.isEmpty { Text("Keine laufenden Apps") }
                    ForEach(running) { app in
                        Button(app.name) { model.addJump(bundleID: app.bundleID, name: app.name) }
                    }
                    Divider()
                    Button("Andere App …") { model.onChooseOtherApp?() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("App hinzufügen, zu der ein Kürzel springt")
            }
            Button {
                dockStore.config.clipboard.shortcutTile.toggle()
            } label: {
                Image(systemName: inTile ? "xmark" : (cfg.shortcutTile ? "sidebar.trailing" : "sidebar.right"))
            }
            .buttonStyle(.plain)
            .help(inTile ? "Kachel ausblenden" : (cfg.shortcutTile ? "Kachel am Bildschirmrand ausblenden" : "Als schmale Kachel am Bildschirmrand zeigen"))
        }
        .clipFont(10, weight: .semibold)
        .foregroundStyle(Color.secondary)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle("Zu App springen")
            if cfg.appJumps.isEmpty {
                Text(inTile ? "Noch keine App-Kürzel." :
                     "＋ fügt eine App hinzu. Ihr Kürzel holt sie nach vorn und setzt den Mauszeiger auf ihr Fenster – auch auf dem zweiten Bildschirm. Das Fenster bleibt, wo es ist.")
                    .clipFont(10.5)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
            }
            ForEach(cfg.appJumps) { jump in jumpRow(jump) }
            if !inTile, let message = model.jumpMessage {
                Text(message)
                    .clipFont(10.5)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
            }

            let snippets = clips.pinned.filter { !$0.abbreviation.isEmpty && $0.kind == .text && $0.page < clips.pageCount }
            if !snippets.isEmpty {
                sectionTitle("Textbausteine")
                ForEach(snippets) { item in
                    HStack(spacing: 6) {
                        keyCap(item.abbreviation, monospaced: true)
                        Text(item.title.isEmpty ? item.preview : item.title)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .clipFont(11.5)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
            }

            let macros = dockStore.config.modules.macros ? dockStore.config.macros.filter { $0.hotKey != nil } : []
            if !macros.isEmpty {
                sectionTitle("Makros")
                ForEach(macros) { macro in
                    HStack(spacing: 6) {
                        Text(macro.name).lineLimit(1)
                        Spacer(minLength: 4)
                        keyCap(macro.hotKey?.display ?? "", monospaced: false)
                    }
                    .clipFont(11.5)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
            }

            let fixed = nimbleShortcuts
            if !fixed.isEmpty {
                sectionTitle("Nimble")
                ForEach(fixed, id: \.0) { name, key in
                    HStack(spacing: 6) {
                        Text(name).lineLimit(1)
                        Spacer(minLength: 4)
                        keyCap(key, monospaced: false)
                    }
                    .clipFont(11.5)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
            }
        }
        .padding(.horizontal, 8)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .clipFont(10, weight: .semibold)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func keyCap(_ text: String, monospaced: Bool) -> some View {
        Text(text)
            .clipFont(10.5, weight: .medium, design: monospaced ? .monospaced : .rounded)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.09)))
            .foregroundStyle(.secondary)
    }

    private func jumpRow(_ jump: AppJump) -> some View {
        let recording = model.recordingJumpID == jump.id
        let hovered = model.hoveredID == jump.id
        return HStack(spacing: 7) {
            Image(nsImage: AppJumper.icon(for: jump.bundleID))
                .resizable()
                .frame(width: 18 * scale, height: 18 * scale)
            Text(jump.name)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !inTile && hovered && !recording {
                Button { model.removeJump(jump.id) } label: {
                    Image(systemName: "xmark").clipFont(9, weight: .bold)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("App entfernen")
            }
            if recording {
                Text("Taste …")
                    .clipFont(10.5, weight: .semibold)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor))
                    .foregroundStyle(.white)
            } else if let key = jump.hotKey {
                keyCap(key.display, monospaced: false)
                    .onTapGesture { if !inTile { model.startRecording(jump.id) } }
                    .help(inTile ? "" : "Klicken, um das Kürzel zu ändern")
            } else if !inTile {
                Button("Kürzel festlegen") { model.startRecording(jump.id) }
                    .buttonStyle(.plain)
                    .clipFont(10.5)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .clipFont(12)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovered ? Color.primary.opacity(0.07) : Color.clear))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hoveredID = jump.id } else if model.hoveredID == jump.id { model.hoveredID = nil }
        }
        .onTapGesture { onJump(jump.bundleID) }
        .help("Klicken: zu \(jump.name) springen")
        .contextMenu {
            if !inTile {
                Button("Kürzel ändern …") { model.startRecording(jump.id) }
                if jump.hotKey != nil { Button("Kürzel entfernen") { model.clearJumpKey(jump.id) } }
                Divider()
                Button("App entfernen") { model.removeJump(jump.id) }
            }
        }
    }

    /// Feste Kürzel von Nimble: Zwischenablage, Docks
    private var nimbleShortcuts: [(String, String)] {
        let config = dockStore.config
        var list: [(String, String)] = []
        if config.modules.clipboard {
            if let key = config.clipboard.hotKey { list.append(("Zwischenablage", key.display)) }
            if let k = config.clipboard.doubleTapKey { list.append(("Zwischenablage ", DoubleTapDetector.label(k) + " (doppelt tippen)")) }
        }
        if config.modules.docks {
            if let key = config.toggleAllHotKey { list.append(("Alle Docks ein/aus", key.display)) }
            for dock in config.docks {
                if let key = dock.hotKey { list.append((dock.name, key.display)) }
            }
        }
        return list
    }
}
