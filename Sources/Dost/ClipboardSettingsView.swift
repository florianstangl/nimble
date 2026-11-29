import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Reiter „Zwischenablage“

/// Nur Einstellungen. Textbausteine legt man direkt im Fenster der Zwischenablage an und bearbeitet sie dort.
struct ClipboardSettingsView: View {
    @ObservedObject var store: DockStore
    @ObservedObject var clips: ClipboardStore
    let controller: DockController
    @StateObject private var permission = PermissionState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                options
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            clips.loadIfNeeded()
            permission.refresh()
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

            Text("Darstellung").font(.headline).padding(.top, 6)
            SliderRow(title: "Schriftgröße", value: $store.config.clipboard.fontScale, range: 0.8...1.6, step: 0.05, percent: true)
                .frame(maxWidth: 420)
            Text("Gilt für alle Texte im Fenster der Zwischenablage und in der Kachel „Kürzel“. 100 % ist die bisherige Größe.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Pinnwand").font(.headline).padding(.top, 6)
            Picker("Seiten", selection: $store.config.clipboard.pinPages) {
                Text("5").tag(5)
                Text("10").tag(10)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)
            Text("Jede Seite hat 10 Plätze (⌘1 … ⌘0). Seite wählen im Fenster: Reiter anklicken, Ziffernblock oder ⌥1 … ⌥9. Textbausteine anlegen, bearbeiten, mit #Kürzel versehen und sortieren geht direkt im Fenster (＋, ⌘N, ⌘E, Ziehen oder ⌥↑↓).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if store.config.clipboard.pinPages < 10, clips.pinned.contains(where: { $0.page >= store.config.clipboard.pinPages }) {
                Text("Auf den Seiten 6 bis 10 liegen noch Einträge. Sie bleiben gespeichert und ihre #Kürzel funktionieren, im Fenster siehst du sie erst wieder mit 10 Seiten.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Kürzel").font(.headline).padding(.top, 6)
            Toggle("Spalte „Kürzel“ als schmale Kachel am Bildschirmrand zeigen", isOn: $store.config.clipboard.shortcutTile)
            Text("Ganz rechts im Fenster der Zwischenablage stehen alle Kürzel auf einen Blick. Dort legst du auch Kürzel an, die zu einer App springen (＋): Die App kommt nach vorn und der Mauszeiger landet auf ihrem Fenster, auch auf einem zweiten Bildschirm. Als Kürzel geht auch ⌃, ⌥ oder ⌘ zusammen mit einer Zusatztaste der Maus (z. B. ⌃⌥ + Maus-Vor). Dafür braucht Dost die Berechtigung „Bedienungshilfen“. Die Kachel lässt sich an jede Stelle ziehen.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Bildschirmfotos").font(.headline).padding(.top, 6)
            HStack {
                Text("Kürzel für ein Bildschirmfoto mit Dost")
                HotKeyRecorder(combo: $store.config.clipboard.screenshot.hotKey, controller: controller)
            }
            Toggle("Nach der Aufnahme im Bearbeitungsfenster öffnen", isOn: $store.config.clipboard.screenshot.openEditor)
            Text("Bereich mit der Maus aufziehen, Leertaste nimmt ein ganzes Fenster, esc bricht ab. Im Bearbeitungsfenster markierst du mit Rechteck, Pfeil, Marker, Text oder verpixelst Stellen. „OK“ (↩) legt das Bild in die Zwischenablage. Bearbeiten geht auch per Rechtsklick auf ein Bild im Fenster der Zwischenablage oder in der Ablage.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !ScreenCapture.hasPermission {
                Text("Für Bildschirmfotos braucht Dost die Freigabe „Bildschirmaufnahme“ (Systemeinstellungen → Datenschutz & Sicherheit). Ohne sie sieht man auf dem Bild nur den Schreibtisch.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Freigabe öffnen …") {
                    ScreenCapture.requestPermission()
                    ScreenCapture.openPrivacySettings()
                }
                .controlSize(.small)
            }
            Toggle("Bildschirmfotos von macOS automatisch in die Zwischenablage übernehmen", isOn: $store.config.clipboard.screenshot.parkSystemScreenshots)
            Text("Mit ⌘⇧3, ⌘⇧4 oder ⌘⇧5 aufgenommene Bilder erscheinen sofort im Fenster der Zwischenablage unter „Bilder“. Die Datei bleibt, wo macOS sie ablegt.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Ablage für Dateien").font(.headline).padding(.top, 6)
            HStack {
                Text("Kürzel zum Öffnen und Schließen")
                HotKeyRecorder(combo: $store.config.clipboard.shelf.hotKey, controller: controller)
            }
            Picker("Anzeige in der Menüleiste", selection: $store.config.clipboard.shelf.indicator) {
                Text("Orangener Punkt am Dost-Symbol").tag(ShelfConfig.Indicator.dot)
                Text("Eigenes Ablage-Symbol mit Anzahl").tag(ShelfConfig.Indicator.icon)
                Text("Keine").tag(ShelfConfig.Indicator.none)
            }
            .frame(maxWidth: 420)
            Text("Der Punkt erscheint, solange Dateien in der Ablage liegen; geöffnet wird sie dann über das Kürzel oder das Dost-Menü. Das eigene Symbol öffnet und schließt die Ablage per Klick, die Zahl zeigt, wie viele Dateien darin liegen, Rechtsklick zeigt die Aktionen.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Durch Schütteln der Maus beim Ziehen öffnen", isOn: $store.config.clipboard.shelf.shake)
            Text("Ziehst du Dateien (z. B. im Finder) und schüttelst dabei kurz die Maus, erscheint die Ablage. Lass die Dateien dort fallen, wechsle in Ruhe Ordner oder App und zieh sie dann von der Ablage an ihr Ziel. Die Ablage merkt sich nur, wo die Dateien liegen. Öffnen geht auch über das Dost-Menü.\n\nKlick auf eine Zeile markiert sie (⌘-Klick weitere, ⇧-Klick einen Bereich); markierte Dateien zieht man gemeinsam. Rechtsklick: Vorschau, als ZIP packen oder entpacken (mehrere Dateien ergeben ein ZIP), Bilder bearbeiten, umwandeln (JPEG, PNG, HEIC), verkleinern, Ortsdaten entfernen, Text erkennen, zu einem PDF zusammenfügen. Das Ergebnis ersetzt die Dateien in der Ablage, die Originale bleiben unverändert. Der Pfeil ↶ oben nimmt den letzten Schritt zurück.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Herausziehen in einen Ordner", selection: $store.config.clipboard.shelf.dragOut) {
                Text("Verschieben (⌥ kopiert)").tag(ShelfConfig.DragOut.move)
                Text("Kopieren (⌘ verschiebt)").tag(ShelfConfig.DragOut.copy)
                Text("Wie im Finder").tag(ShelfConfig.DragOut.system)
            }
            .frame(maxWidth: 420)
            Text("Gilt für Ordner im Finder, auf dem Schreibtisch und in Docks. Andere Apps (Mail, Browser …) bekommen die Datei wie gewohnt. „Wie im Finder“: gleiches Laufwerk verschieben, anderes kopieren. Die Taste gilt beim Loslassen.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Position", selection: $store.config.clipboard.shelf.position) {
                Text("Unter dem Menüleistensymbol").tag(ShelfConfig.Position.menuBar)
                Text("An der Maus").tag(ShelfConfig.Position.mouse)
            }
            .frame(maxWidth: 380)
            Toggle("Dateien nach dem Ablegen entfernen", isOn: $store.config.clipboard.shelf.removeAfterDrop)
            Text("Was eine andere App annimmt, verlässt die Ablage. Ausschalten, um Dateien an mehrere Ziele zu ziehen. Verschobene Dateien gehen immer raus.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Nach dem Ablegen in einer anderen App schließen", isOn: $store.config.clipboard.shelf.closeAfterDrop)
            Toggle("Beim Schließen leeren", isOn: $store.config.clipboard.shelf.clearOnClose)
            Text("Sonst bleibt der Inhalt erhalten und ist beim nächsten Öffnen wieder da (bis Dost beendet wird).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                (NSApp.delegate as? AppDelegate)?.showShelf()
            } label: {
                Label("Jetzt öffnen", systemImage: "tray.and.arrow.down")
            }

            Text("Ausschneiden im Finder").font(.headline).padding(.top, 6)
            Toggle("Dateien im Finder mit ⌘X ausschneiden und mit ⌘V verschieben", isOn: $store.config.clipboard.finderCut)
            Text("Markiere Dateien im Finder, drück ⌘X, wechsle in den Zielordner und drück ⌘V: Die Dateien werden verschoben statt kopiert. Beim Umbenennen und in Textfeldern bleibt ⌘X ganz normal. Ausschalten, wenn du das nie brauchst.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if store.config.clipboard.finderCut && !permission.granted {
                Text("Dafür braucht Dost die Berechtigung „Bedienungshilfen“.")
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
