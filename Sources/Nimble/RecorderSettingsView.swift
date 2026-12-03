import SwiftUI
import AppKit

// MARK: - Reiter „Aufnahme“

struct RecorderSettingsView: View {
    @ObservedObject var store: DockStore
    let controller: DockController

    private var cfg: Binding<RecorderConfig> { $store.config.recorder }

    var body: some View {
        Form {
            Section {
                LabeledContent("Kürzel") { HotKeyRecorder(combo: cfg.hotKey, controller: controller) }
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { ScreenRecorder.shared.toggle() }
                } label: {
                    Label("Jetzt aufnehmen", systemImage: "record.circle")
                }
                Toggle("Countdown 3 – 2 – 1 vor dem Start", isOn: cfg.countdown)
            } header: { Text("Starten") } footer: {
                Hint("Das Kürzel öffnet die Auswahl; während der Aufnahme beendet es sie und sichert.")
            }

            Section {
                Picker("Mikrofon (deine Stimme)", selection: Binding(
                    get: { store.config.recorder.microphone ? (store.config.recorder.microphoneID ?? "default") : "off" },
                    set: { v in
                        store.config.recorder.microphone = v != "off"
                        store.config.recorder.microphoneID = (v == "off" || v == "default") ? nil : v
                    })) {
                    Text("Aus").tag("off")
                    Divider()
                    Text("Standard von macOS").tag("default")
                    ForEach(Microphones.all) { Text($0.name).tag($0.id) }
                }
                Toggle("Systemton (Ton des Macs, z. B. andere im Meeting)", isOn: cfg.systemAudio)
            } header: { Text("Ton") } footer: {
                Hint("Bitte nur aufzeichnen, wenn alle einverstanden sind.", more: "Der Systemton wird direkt abgegriffen – auch mit Kopfhörern hört man die anderen. Die Datei bekommt eine gemischte Tonspur und beide Quellen zusätzlich getrennt, damit du sie beim Bearbeiten einzeln lauter oder leiser stellen kannst.")
            }

            Section {
                Picker("Mauszeiger", selection: cfg.cursor) {
                    Text("Normal").tag(RecorderConfig.Cursor.normal)
                    Text("Farbiger Punkt").tag(RecorderConfig.Cursor.dot)
                }
                Toggle("Klicks mit Wellen hervorheben", isOn: cfg.highlightClicks)
                if store.config.recorder.cursor == .dot || store.config.recorder.highlightClicks {
                    Picker("Farbe", selection: cfg.dotColor) {
                        Text("Gelb").tag(RecorderConfig.DotColor.yellow)
                        Text("Rot").tag(RecorderConfig.DotColor.red)
                        Text("Blau").tag(RecorderConfig.DotColor.blue)
                        Text("Grün").tag(RecorderConfig.DotColor.green)
                    }
                }
            } header: { Text("Für Hilfevideos") } footer: {
                Hint("Punkt und Wellen werden gleich beim Aufnehmen eingezeichnet – die Datei ist sofort fertig.")
            }

            Section {
                Picker("Rahmen um den Bereich", selection: cfg.frameColor) {
                    Text("Neongrün").tag(RecorderConfig.FrameColor.neon)
                    Text("Gold").tag(RecorderConfig.FrameColor.gold)
                }
                Toggle("Mac während der Aufnahme wach halten", isOn: cfg.keepAwake)
                Toggle("Höchstdauer", isOn: Binding(get: { store.config.recorder.maxMinutes > 0 },
                                                   set: { store.config.recorder.maxMinutes = $0 ? 60 : 0 }))
                if store.config.recorder.maxMinutes > 0 {
                    LabeledContent("Nach") {
                        HStack(spacing: 6) {
                            TextField("", value: Binding(get: { store.config.recorder.maxMinutes },
                                                         set: { store.config.recorder.maxMinutes = min(max($0, 1), 1440) }),
                                      format: .number)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 56)
                            Stepper("", value: Binding(get: { store.config.recorder.maxMinutes },
                                                       set: { store.config.recorder.maxMinutes = min(max($0, 1), 1440) }),
                                    in: 1...1440, step: 5)
                                .labelsHidden()
                            Text("Minuten")
                        }
                    }
                }
                Toggle("Nach der Aufnahme das Fenster zum Bearbeiten und Exportieren öffnen", isOn: cfg.openEditor)
            } header: { Text("Während und nach der Aufnahme") } footer: {
                Hint("Aufgenommen wird in hoher Qualität, das Format wählst du beim Exportieren.", more: "Eine Minute vor der Höchstdauer kommt ein Hinweis, dann wird automatisch gesichert. Die Aufnahme braucht etwa 2–4 GB je Stunde; Format, Auflösung und Qualität wählst du danach beim Exportieren – oder nur den Ton. Ohne das Fenster wird die Aufnahme gleich in Originalqualität gesichert, praktisch für lange Meetings. Bei knappem Speicherplatz (unter 2 GB) beendet Nimble die Aufnahme vorsorglich.")
            }

            Section {
                LabeledContent("Ordner") {
                    HStack {
                        Text(RecordingFiles.targetFolder(store.config.recorder).path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Ändern …") { chooseFolder() }
                        if store.config.recorder.folder != nil {
                            Button("Wie Bildschirmfotos") { store.config.recorder.folder = nil }
                        }
                    }
                }
                Button {
                    VideoEditorWindow.chooseAndOpen()
                } label: {
                    Label("Aufnahme bearbeiten …", systemImage: "scissors")
                }
            } header: { Text("Speicherort") } footer: {
                Hint("Standard ist der Ordner für Bildschirmfotos (meist der Schreibtisch). Dateiname wie bei macOS: „Bildschirmaufnahme 2026-12-01 um 09.12.33.mp4“.")
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Wählen"
        panel.directoryURL = RecordingFiles.targetFolder(store.config.recorder)
        if panel.runModal() == .OK, let url = panel.url { store.config.recorder.folder = url.path }
    }
}
