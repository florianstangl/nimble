import AppKit
import AVKit
import SwiftUI

// MARK: - Editor-Fenster (Ansicht)

struct VideoEditorView: View {
    @ObservedObject var model: VideoEditModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PlayerView(player: model.player)
                    .background(Color.black)
                    .frame(minHeight: 220)
                TransportBar(model: model)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
                EditToolbar(model: model)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                HStack(spacing: 0) {
                    LaneHeaders(model: model)
                        .frame(width: 140)
                    TimelineRepresentable(model: model)
                }
                .frame(height: TimelineMetrics.height(audioLanes: model.sources.count))
                .padding(.leading, 10)
                .padding(.bottom, 12)
            }
            // Jeder Bereich bleibt in seinem Platz: Wird es eng, wird abgeschnitten statt unter die Export-Leiste zu ragen
            .frame(minWidth: 0, maxWidth: .infinity)
            .clipped()
            Divider()
            ExportSidebar(model: model)
                .frame(width: 270)
                .clipped()
                .background(Color(nsColor: .windowBackgroundColor))
        }
        // Mindestgröße des Fensters: Bearbeitung (650) + Export-Leiste (270). SwiftUI setzt daraus `minSize`.
        .frame(minWidth: 920, minHeight: 600)
        .overlay(alignment: .top) {
            if let message = model.message {
                HStack(spacing: 8) {
                    Text(message)
                    Button { model.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 10)
            }
        }
        .overlay {
            if let p = model.exportProgress {
                VStack(spacing: 10) {
                    Text(model.exportTitle).font(.headline)
                    ProgressView(value: p).frame(width: 260)
                    Text("\(Int(p * 100)) %").monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(22)
                .overlay(alignment: .topTrailing) {
                    Button { model.cancelExport() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Export abbrechen (esc)")
                    .padding(8)
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}

extension View {
    /// Knöpfe im Editor: Glas ab macOS 26, sonst umrandet
    @ViewBuilder func editorButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Zeit links, Abspielknöpfe in der Mitte, Länge rechts
struct TransportBar: View {
    @ObservedObject var model: VideoEditModel

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(VideoEditModel.clock(model.current))
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("/ \(VideoEditModel.clock(model.keptDuration))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Button { model.seek(to: 0) } label: { Image(systemName: "backward.end.fill") }
                    .help("Zum Anfang (Pos1)")
                Button { model.step(-1.0 / 30) } label: { Image(systemName: "backward.frame.fill") }
                    .help("Ein Bild zurück (←, mit ⇧ eine Sekunde)")
                Button { model.togglePlay() } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 30, height: 22)
                }
                .editorButton(prominent: true)
                .controlSize(.large)
                .help("Abspielen/Anhalten (Leertaste)")
                Button { model.step(1.0 / 30) } label: { Image(systemName: "forward.frame.fill") }
                    .help("Ein Bild vor (→, mit ⇧ eine Sekunde)")
                Button { model.seek(to: model.keptDuration) } label: { Image(systemName: "forward.end.fill") }
                    .help("Zum Ende (Ende)")
            }
            .buttonStyle(.borderless)
            .disabled(!model.loaded)

            HStack(spacing: 6) {
                if model.state.changesResult {
                    Text("vorher \(VideoEditModel.clock(model.duration))")
                        .foregroundStyle(.tertiary)
                        .strikethrough()
                }
            }
            .monospacedDigit()
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Schneiden, Löschen, Standbild, Rückgängig, Zoom (für Ton gibt es das Lautsprecher-Symbol an der Spur)
struct EditToolbar: View {
    @ObservedObject var model: VideoEditModel

    private var zoomLevel: Binding<Double> {
        Binding(get: {
            let m = model.maxZoom
            return m > 1 ? log(model.zoom) / log(m) : 0
        }, set: { model.zoom = exp($0 * log(model.maxZoom)) })
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { model.cut() } label: { Label("Schneiden", systemImage: "scissors") }
                .editorButton()
                .help("An der roten Linie alle Spuren schneiden (S)")
            // Ton gewählt: kein eigener Knopf – ganz stumm über das Lautsprecher-Symbol an der Spur,
            // eine einzelne Stelle mit ⌫ oder per Rechtsklick (dort auch „Ton zurückholen“)
            if model.selection?.isVideo != false {
                Button { model.deleteSelection() } label: { Label("Löschen", systemImage: "trash") }
                    .editorButton()
                    .disabled(model.selection == nil)
                    .help("Ausgewählten Teil herausnehmen, Bild und Ton (⌫)")
            }
            if model.selection?.isVideo == true {
                if model.selectionIsFrozen {
                    Button { model.restoreSelection() } label: { Label("Bild zurückholen", systemImage: "play.rectangle") }
                        .editorButton()
                        .help("Hier wieder das Video zeigen")
                } else {
                    Button { model.freezeSelection() } label: { Label("Standbild", systemImage: "pause.rectangle") }
                        .editorButton()
                        .help("Nur das Bild anhalten – der Ton läuft weiter (F)")
                }
            }

            Text(info)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)

            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .disabled(!model.canUndo)
                .help("Rückgängig (⌘Z)")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless)
                .disabled(!model.canRedo)
                .help("Wiederholen (⇧⌘Z)")
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary).padding(.leading, 6)
            Slider(value: zoomLevel, in: 0...1)
                .controlSize(.small)
                .frame(width: 90)
                .disabled(model.maxZoom <= 1)
                .help("Zeitleiste vergrößern (⌘+ / ⌘−, Trackpad: zwei Finger auseinander)")
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
        }
        .disabled(!model.loaded)
    }

    private var info: String {
        guard let sel = model.selection else {
            return "S schneidet an der roten Linie · Bild oder Ton anklicken, dann ⌫"
        }
        let from = VideoEditModel.clock(model.timeline.output(sel.range.lowerBound))
        let to = VideoEditModel.clock(model.timeline.output(sel.range.upperBound))
        if sel.isVideo {
            return model.selectionIsFrozen ? "Bild \(from) – \(to) steht, Ton läuft weiter" : "Bild \(from) – \(to)"
        }
        let name = model.sources.first { $0.id == sel.lane }?.name ?? "Ton"
        return model.selectionIsMuted ? "\(name) \(from) – \(to) ist still · Rechtsklick holt ihn zurück"
                                      : "\(name) \(from) – \(to) · Linie ziehen: leiser/lauter, Punkte: ein-/ausblenden · ⌫ macht still"
    }
}

/// Namen der Spuren links neben der Zeitleiste (gleiche Höhen wie dort)
struct LaneHeaders: View {
    @ObservedObject var model: VideoEditModel

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: TimelineMetrics.ruler + TimelineMetrics.gap)
            header(symbol: "film", name: "Bild", detail: nil, color: .white)
                .frame(height: TimelineMetrics.video)
            ForEach(model.sources) { s in
                Color.clear.frame(height: TimelineMetrics.gap)
                HStack(spacing: 0) {
                    header(symbol: s.volume > 0.001 ? s.symbol : (s.isMic ? "mic.slash.fill" : "speaker.slash.fill"),
                           name: s.name, detail: s.volume > 0.001 ? "\(Int(s.volume * 100)) %" : "stumm",
                           color: TimelineMetrics.swiftUIColor(for: s))
                    Button {
                        model.setVolume(s.volume > 0.001 ? 0 : 1, for: s.id)
                    } label: {
                        Image(systemName: s.volume > 0.001 ? "speaker.wave.2" : "speaker.slash")
                            .frame(width: 18)
                    }
                    .buttonStyle(.borderless)
                    .padding(.trailing, 8)
                    .help(s.volume > 0.001 ? "\(s.name) ganz stumm schalten" : "\(s.name) wieder einschalten")
                }
                .frame(height: TimelineMetrics.audio)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, 6)
    }

    private func header(symbol: String, name: String, detail: String?, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                if let detail { Text(detail).font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(detail == nil ? 0.05 : 0)))
    }
}

/// Rechte Spalte: Ton regeln, Format, Auflösung, Qualität, geschätzte Größe, Exportieren
struct ExportSidebar: View {
    @ObservedObject var model: VideoEditModel

    private var options: Binding<ExportOptions> { $model.options }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exportieren").font(.title3.weight(.semibold))

            section("Lautstärke") {
                if model.sources.isEmpty {
                    Text("Kein Ton aufgenommen").foregroundStyle(.secondary)
                }
                ForEach(model.sources) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Image(systemName: s.symbol)
                                .foregroundStyle(TimelineMetrics.swiftUIColor(for: s))
                                .frame(width: 18)
                            Text(s.name)
                            Spacer()
                            Text("\(Int(s.volume * 100)) %").monospacedDigit().foregroundStyle(.secondary)
                        }
                        // Mitte = 100 %; rechts verstärkt Nimble selbst bis 400 % (sanft begrenzt, kein Knacksen)
                        Slider(value: Binding(get: { AudioGain.slider(forVolume: s.volume) },
                                              set: { v in
                                                  // nahe der Mitte auf genau 100 % einrasten
                                                  let vol = abs(v - 0.5) < 0.015 ? 1 : AudioGain.volume(forSlider: v)
                                                  model.setVolume(vol, for: s.id)
                                              }), in: 0...1)
                            .controlSize(.small)
                    }
                }
                if model.sources.count > 1 {
                    Hint("Eine Quelle ganz stumm schalten, um z. B. nur deine Stimme zu exportieren.",
                         more: "Die Mitte ist 100 %. Rechts davon verstärkt Nimble bis 400 % – ein sanfter Begrenzer hält die lauten Stellen unter der Grenze, damit nichts knackst. Vorschau und Export klingen gleich.")
                }
            }

            if model.pointer != nil && model.options.format.isVideo {
                section("Mauszeiger") {
                    // Segmente nach Textbreite (der SwiftUI-Picker macht alle so breit wie „Zeigepunkt“)
                    TabBar(titles: PointerStyle.allCases.map(\.label),
                           selected: PointerStyle.allCases.firstIndex(of: model.pointerStyle) ?? 0) {
                        model.pointerStyle = PointerStyle.allCases[$0]
                    }
                    .fixedSize()
                    if model.pointerStyle == .dot {
                        ColorPicker("Farbe", selection: Binding(
                            get: { Color(nsColor: NSColor(hex: model.pointerHex) ?? .systemYellow) },
                            set: { model.pointerHex = NSColor($0).hexString }
                        ), supportsOpacity: false)
                        Hint("Farbiger Punkt mit schwarzem Rand, bei jedem Klick ein Kreis – für Hilfevideos.")
                    }
                }
            }

            section("Format") {
                Picker("", selection: options.format) {
                    ForEach(ExportOptions.Format.available) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if model.options.format.isText {
                    Hint("Schreibt ab, was gesagt wird – auf deinem Mac, nichts wird gesendet.",
                         more: "Die Textdatei ziehst du z. B. in Claude oder ChatGPT und lässt dir daraus ein Protokoll machen. Mit Mikrofon und Systemton steht „Ich“ bzw. „Andere“ vor jedem Absatz, dazu die Zeit. Schnitte und stumme Stellen gelten auch für das Transkript.")
                } else if !model.options.format.isVideo {
                    Hint(model.options.format == .m4a ? "M4A spielt überall (auch Windows und Handy) und ist kleiner als MP3 bei gleicher Qualität."
                                                      : "WAV ist unkomprimiert – ideal zum Weiterbearbeiten, aber groß.")
                }
            }

            if model.options.format.isText {
                section("Sprache") {
                    Picker("Gesprochen wird", selection: $model.transcriptLanguage) {
                        ForEach(Transcript.languages, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
            }

            if model.options.format.isVideo {
                section("Video") {
                    Picker("Auflösung", selection: options.resolution) {
                        ForEach(ExportOptions.Resolution.allCases) { r in
                            Text(resolutionLabel(r)).tag(r)
                        }
                    }
                    Picker("Qualität", selection: options.quality) {
                        ForEach(ExportOptions.Quality.allCases) { Text($0.label).tag($0) }
                    }
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 8) {
                Text(model.options.format.isText
                     ? "Länge \(VideoEditModel.clock(model.keptDuration)) · dauert \(Transcript.estimate(seconds: model.keptDuration, sources: model.sources.filter { $0.volume > 0.001 }.count))"
                     : "Länge \(VideoEditModel.clock(model.keptDuration)) · etwa \(model.estimatedSize)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button {
                    model.export()
                } label: {
                    Label(model.options.format.isText ? "Transkribieren" : model.options.format.isVideo ? "Video exportieren" : "Ton exportieren",
                          systemImage: model.options.format.isText ? "text.quote" : "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .editorButton(prominent: true)
                .controlSize(.large)
                .disabled(!model.loaded || model.exportProgress != nil)
                .help("Als neue Datei in deinen Ordner – das Original bleibt (⌘E)")
                if model.isDraft && !model.videoSaved {
                    Button {
                        model.saveAsRecorded()
                    } label: {
                        Label("Sofort sichern", systemImage: "tray.and.arrow.down").frame(maxWidth: .infinity)
                    }
                    .editorButton()
                    .controlSize(.large)
                    .disabled(!model.canSaveAsRecorded || model.exportProgress != nil)
                    .help("Video so, wie es aufgenommen wurde – ohne Mauszeiger, ohne Wartezeit")
                    Hint(model.canSaveAsRecorded ? "So wie aufgenommen, ohne Mauszeiger – ohne Wartezeit. Ideal für Calls."
                                                 : "Nach Schnitten oder geänderter Lautstärke bitte exportieren.")
                }
                ForEach(model.exported, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        if url.pathExtension == "txt" {
                            Button("Kopieren") { model.copyText(of: url) }
                                .buttonStyle(.link)
                        }
                        Button("Zeigen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonStyle(.link)
                    }
                    .font(.caption)
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func resolutionLabel(_ r: ExportOptions.Resolution) -> String {
        let size = ExportOptions(format: .mp4, resolution: r, quality: .high).outputSize(for: model.naturalSize)
        guard model.naturalSize.width > 0 else { return r.label }
        return "\(r.label) · \(Int(size.width)) × \(Int(size.height))"
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        return v
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}
