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
                    .overlay(TapLayer(model: model))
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
                Button {
                    if let id = model.selectedCoverID { model.removeCover(id) } else { model.deleteSelection() }
                } label: { Label("Löschen", systemImage: "trash") }
                    .editorButton()
                    .disabled(model.selection == nil && model.selectedCoverID == nil)
                    .help(model.selectedCoverID != nil ? "Unschärfe entfernen (⌫)" : "Ausgewählten Teil herausnehmen, Bild und Ton (⌫)")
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
        if model.follow != nil { return "Der Bereich folgt der Maus – loslassen beendet ihn" }
        if let c = model.selectedCover {
            let a = VideoEditModel.clock(model.timeline.output(c.range.lowerBound))
            let b = VideoEditModel.clock(model.timeline.output(c.range.upperBound))
            return "\(c.look == .blur ? "Unscharf" : "Schwarz") \(a) – \(b) · „Halten“ im Bild: Video läuft, Bereich folgt der Maus"
        }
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

            if model.options.format.isVideo {
                section("Unschärfe") {
                    let count = model.state.covers.count
                    HStack {
                        Text(count == 0 ? "Kein Bereich" : count == 1 ? "1 Bereich" : "\(count) Bereiche")
                            .foregroundStyle(count == 0 ? .secondary : .primary)
                        Spacer()
                        if count > 0 {
                            Button("Alle entfernen") { model.removeAllCovers() }
                                .controlSize(.small)
                        }
                    }
                    Picker("", selection: Binding(get: { model.selectedCover?.look ?? model.coverLook },
                                                  set: { model.setCoverLook($0) })) {
                        Text("Unscharf").tag(Cover.Look.blur)
                        Text("Schwarz").tag(Cover.Look.black)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Hint("Rechteck im Bild aufziehen: Ab hier ist der Bereich unscharf, zuerst für 3 Sekunden.",
                         more: "„Halten“ am Bereich gedrückt halten: Das Video läuft, und der Bereich folgt deiner Maus – z. B. beim Scrollen. Loslassen beendet ihn. Bewegt er sich, wird er etwas größer verdeckt, weil die Hand dem Bild hinterherläuft. Den Bereich ziehen verschiebt ihn, die Ecken ändern die Größe, ⌫ löscht ihn. Anfang und Ende ziehst du am blauen Balken in der Bildspur. Für Passwörter und Kontonummern ist „Schwarz“ die sicherste Wahl.")
                }
                section("Fingertipps") {
                    HStack {
                        Text(model.state.taps.isEmpty ? "Keine gesetzt" : model.state.taps.count == 1 ? "1 Tipp" : "\(model.state.taps.count) Tipps")
                            .foregroundStyle(model.state.taps.isEmpty ? .secondary : .primary)
                        Spacer()
                        if !model.state.taps.isEmpty {
                            Button("Alle entfernen") { model.removeAllTaps() }
                                .controlSize(.small)
                        }
                    }
                    ColorPicker("Farbe", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: model.pointerHex) ?? .systemYellow) },
                        set: { model.pointerHex = NSColor($0).hexString }
                    ), supportsOpacity: false)
                    Hint("Klick ins Bild setzt an der Abspielposition einen Tipp – z. B. wo du auf dem iPhone getippt hast.",
                         more: "Der Tipp erscheint im Video als Fingerkuppe mit einem Ring, der sich ausbreitet (0,7 s). Ein sichtbarer Tipp lässt sich verschieben (ziehen) oder per Klick entfernen; ⌘Z nimmt jeden Schritt zurück. In der Bildspur zeigt ein Punkt, wo Tipps liegen.")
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
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name").font(.caption).foregroundStyle(.secondary)
                    TextField(model.suggestedName, text: $model.fileName)
                        .textFieldStyle(.roundedBorder)
                        .help("So heißt die Datei – leer lassen für den Vorschlag. Endung (.mp4 …) setzt Nimble selbst.")
                }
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
                                                 : "Nach einer Änderung bitte exportieren.")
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

/// Fläche über der Vorschau. Klick setzt einen Fingertipp, Klick auf einen sichtbaren entfernt ihn, Ziehen verschiebt ihn.
/// Ein aufgezogenes Rechteck verdeckt den Bereich (Unschärfe). Der gewählte Bereich hat einen Rahmen – ziehen verschiebt,
/// Ecken ändern die Größe – und eine kleine Leiste: „Halten“ lässt das Video laufen, der Bereich folgt dabei der Maus.
struct TapLayer: NSViewRepresentable {
    @ObservedObject var model: VideoEditModel
    func makeNSView(context: Context) -> TapLayerView { TapLayerView(model: model) }
    func updateNSView(_ nsView: TapLayerView, context: Context) {
        nsView.refreshCursor()
        nsView.needsDisplay = true
    }
}

final class TapLayerView: NSView {
    private let model: VideoEditModel

    /// Was gerade mit der Maus geschieht
    private enum Drag {
        /// Fingertipp (Index) verschieben
        case tap(Int)
        /// Noch offen: Klick = Fingertipp, Ziehen = neuer Bereich
        case empty
        case move(Cover)
        /// `corner`: gezogene Ecke, die gegenüberliegende bleibt stehen
        case resize(Cover, corner: Int)
        /// Bereich folgt der Maus; Abstand der Maus zu seiner Mitte
        case follow(dx: CGFloat, dy: CGFloat)
    }
    private var drag: Drag?
    private var start = NSPoint.zero
    private var now = NSPoint.zero
    private var dragged: Bool { hypot(now.x - start.x, now.y - start.y) >= 3 }

    init(model: VideoEditModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Wo das Bild in der Vorschau liegt (eingepasst, wie `AVPlayerView` mit `.resizeAspect`)
    @MainActor var videoRect: NSRect {
        let size = model.naturalSize
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let k = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * k, h = size.height * k
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    /// Ort im Bild 0…1, oben links
    @MainActor private func normalized(_ p: NSPoint) -> (x: Double, y: Double) {
        let r = videoRect
        return (Double((p.x - r.minX) / r.width), Double((r.maxY - p.y) / r.height))
    }

    @MainActor private func point(of tap: EditState.Tap) -> NSPoint {
        let r = videoRect
        return NSPoint(x: r.minX + CGFloat(tap.x) * r.width, y: r.maxY - CGFloat(tap.y) * r.height)
    }

    @MainActor private func hit(_ p: NSPoint) -> Int? {
        let radius = max(10, model.tapRadiusFraction * videoRect.width * 1.3)
        return model.visibleTaps
            .map { ($0.index, hypot(point(of: $0.tap).x - p.x, point(of: $0.tap).y - p.y)) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?.0
    }

    // MARK: Bereiche

    /// 0…1 (oben links) → Fläche
    @MainActor private func viewRect(_ n: CGRect) -> NSRect {
        let r = videoRect
        return NSRect(x: r.minX + n.minX * r.width, y: r.maxY - n.maxY * r.height, width: n.width * r.width, height: n.height * r.height)
    }

    /// Fläche → 0…1 (oben links)
    @MainActor private func normalized(_ v: NSRect) -> CGRect {
        let r = videoRect
        return CGRect(x: (v.minX - r.minX) / r.width, y: (r.maxY - v.maxY) / r.height, width: v.width / r.width, height: v.height / r.height)
    }

    /// Gewählter Bereich, wenn er an der Abspielposition zu sehen ist, mit seiner Lage – auch mitten im Ziehen
    @MainActor private var selected: (cover: Cover, rect: NSRect)? {
        if let f = model.follow {
            return (f.cover, viewRect(CGRect(x: f.center.x - f.cover.width / 2, y: f.center.y - f.cover.height / 2,
                                             width: f.cover.width, height: f.cover.height)))
        }
        let s = model.timeline.source(model.current)
        guard let cover = model.selectedCover, cover.visible(at: s) else { return nil }
        let r = viewRect(cover.rect(at: s))
        switch drag {
        case .move(let c) where c.id == cover.id && dragged:
            return (cover, r.offsetBy(dx: now.x - start.x, dy: now.y - start.y))
        case .resize(let c, let corner) where c.id == cover.id:
            return (cover, resized(r, corner: corner))
        default:
            return (cover, r)
        }
    }

    /// Ecken: 0 unten links, 1 unten rechts, 2 oben links, 3 oben rechts
    private static func corners(_ r: NSRect) -> [NSPoint] {
        [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY)]
    }

    /// Kleinste Kantenlänge beim Aufziehen (Punkte)
    private static let minSide: CGFloat = 10

    private func resized(_ r: NSRect, corner: Int) -> NSRect {
        let fixed = Self.corners(r)[3 - corner], from = Self.corners(r)[corner]
        let left = corner % 2 == 0, bottom = corner < 2
        var x = from.x + now.x - start.x, y = from.y + now.y - start.y
        x = left ? min(x, fixed.x - Self.minSide) : max(x, fixed.x + Self.minSide)
        y = bottom ? min(y, fixed.y - Self.minSide) : max(y, fixed.y + Self.minSide)
        return NSRect(x: min(x, fixed.x), y: min(y, fixed.y), width: abs(x - fixed.x), height: abs(y - fixed.y))
    }

    // MARK: Leiste am Bereich

    enum BarButton: CaseIterable { case follow, look, remove }
    static let barHeight: CGFloat = 28

    /// Leiste unter dem Bereich; ist dort kein Platz, darüber – sonst unten hinein
    @MainActor func barRects(for r: NSRect) -> [BarButton: NSRect] {
        let widths: [(BarButton, CGFloat)] = [(.follow, 88), (.look, 32), (.remove, 32)]
        let total = widths.reduce(0) { $0 + $1.1 }
        var y = r.minY - Self.barHeight - 8
        if y < bounds.minY + 4 { y = r.maxY + 8 }
        if y + Self.barHeight > bounds.maxY - 4 { y = max(r.minY + 6, bounds.minY + 4) }
        var x = min(max(r.midX - total / 2, bounds.minX + 4), max(bounds.maxX - total - 4, bounds.minX + 4))
        var out: [BarButton: NSRect] = [:]
        for (button, w) in widths {
            out[button] = NSRect(x: x, y: y, width: w, height: Self.barHeight)
            x += w
        }
        return out
    }

    // MARK: Maus

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            let p = convert(event.locationInWindow, from: nil)
            start = p
            now = p
            guard model.loaded else { return }
            // Gewählter Bereich zuerst: Leiste, Ecken, Fläche
            if let (cover, r) = selected {
                if let button = barRects(for: r).first(where: { $0.value.contains(p) })?.key {
                    switch button {
                    case .follow:
                        model.beginFollow(cover.id)
                        if model.follow != nil { drag = .follow(dx: r.midX - p.x, dy: r.midY - p.y) }
                    case .look: model.setCoverLook(cover.look == .blur ? .black : .blur)
                    case .remove: model.removeCover(cover.id)
                    }
                    needsDisplay = true
                    return
                }
                if let corner = Self.corners(r).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= 9 }) {
                    pause()
                    drag = .resize(cover, corner: corner)
                    return
                }
            }
            guard videoRect.contains(p) else { return }
            if let i = hit(p) {
                drag = .tap(i)
                return
            }
            let s = model.timeline.source(model.current)
            if let cover = model.visibleCovers.last(where: { viewRect($0.rect(at: s)).contains(p) }) {
                pause()
                model.selectedCoverID = cover.id
                drag = .move(cover)
            } else {
                pause()   // Zeitpunkt festhalten: Hier beginnt der Tipp oder der Bereich
                drag = .empty
            }
            needsDisplay = true
        }
    }

    @MainActor private func pause() { if model.playing { model.togglePlay() } }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard let drag else { return }
            now = convert(event.locationInWindow, from: nil)
            if case .follow(let dx, let dy) = drag {
                let n = normalized(NSPoint(x: now.x + dx, y: now.y + dy))
                model.moveFollow(x: n.x, y: n.y)
            }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard let d = drag else { return }
            now = convert(event.locationInWindow, from: nil)
            let wasDragged = dragged, preview = selected?.rect
            drag = nil
            needsDisplay = true
            switch d {
            case .tap(let i):
                guard wasDragged else { model.removeTap(i); return }
                let n = normalized(clamped(now))
                model.moveTap(i, x: n.x, y: n.y)
            case .empty:
                if wasDragged {
                    let r = drawnRect
                    if r.width >= Self.minSide, r.height >= Self.minSide { model.addCover(normalized(r)) }
                } else if model.selectedCoverID != nil {
                    model.selectedCoverID = nil   // Klick daneben hebt nur die Auswahl auf
                } else {
                    let n = normalized(start)
                    model.addTap(x: n.x, y: n.y)
                }
            case .move(let cover):
                guard wasDragged else { return }
                let r = videoRect
                model.changeCover(cover.id) { $0.shift(dx: (now.x - start.x) / r.width, dy: -(now.y - start.y) / r.height) }
            case .resize(let cover, _):
                guard wasDragged, let preview else { return }
                let n = normalized(preview), old = cover.rect(at: model.timeline.source(model.current))
                model.changeCover(cover.id) {
                    $0.width = n.width
                    $0.height = n.height
                    $0.shift(dx: n.midX - old.midX, dy: n.midY - old.midY)
                }
            case .follow:
                model.endFollow()
            }
        }
    }

    @MainActor private func clamped(_ p: NSPoint) -> NSPoint {
        let r = videoRect
        return NSPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    /// Gerade aufgezogenes Rechteck, im Bild
    @MainActor private var drawnRect: NSRect {
        let a = clamped(start), b = clamped(now)
        return NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    // MARK: Zeichnen

    /// Beim Ziehen: Umriss an der neuen Stelle (das Bild zeichnet ihn erst nach dem Loslassen neu)
    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            if case .tap = drag, dragged {
                let r = model.tapRadiusFraction * videoRect.width
                let circle = NSBezierPath(ovalIn: NSRect(x: now.x - r, y: now.y - r, width: r * 2, height: r * 2))
                (NSColor(cgColor: model.pointerColor) ?? .systemYellow).withAlphaComponent(0.45).setFill()
                circle.fill()
                NSColor.white.setStroke()
                circle.lineWidth = 2
                circle.stroke()
            }
            if case .empty = drag, dragged { drawFrame(drawnRect, fill: 0.35) }
            guard let (cover, r) = selected else { return }
            let following = model.follow != nil
            var moving = false
            switch drag { case .move, .resize: moving = dragged; default: break }
            drawFrame(r, fill: following ? 0.55 : (moving ? 0.35 : 0), color: following ? .systemRed : .white)
            if !following {
                for c in Self.corners(r) {
                    let knob = NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
                    NSColor.white.setFill()
                    knob.fill()
                    NSColor.black.withAlphaComponent(0.6).setStroke()
                    knob.stroke()
                }
            }
            if !moving { drawBar(for: r, cover: cover, following: following) }
        }
    }

    private func drawFrame(_ r: NSRect, fill: CGFloat, color: NSColor = .white) {
        if fill > 0 {
            NSColor.black.withAlphaComponent(fill).setFill()
            r.fill()
        }
        let path = NSBezierPath(rect: r)
        NSColor.black.withAlphaComponent(0.5).setStroke()
        path.lineWidth = 3.5
        path.stroke()
        color.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    @MainActor private func drawBar(for r: NSRect, cover: Cover, following: Bool) {
        let rects = barRects(for: r)
        guard let follow = rects[.follow], let look = rects[.look], let remove = rects[.remove] else { return }
        let whole = follow.union(look).union(remove)
        let shape = NSBezierPath(roundedRect: whole, xRadius: Self.barHeight / 2, yRadius: Self.barHeight / 2)
        (following ? NSColor.systemRed : NSColor(white: 0.12, alpha: 0.94)).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.25).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        if following {
            let text = "Loslassen = Ende" as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: whole.midX - size.width / 2, y: whole.midY - size.height / 2), withAttributes: attrs)
            return
        }
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: follow.minX + 13, y: follow.midY - 5, width: 10, height: 10)).fill()
        let text = "Halten" as NSString
        text.draw(at: NSPoint(x: follow.minX + 30, y: follow.midY - text.size(withAttributes: attrs).height / 2), withAttributes: attrs)
        Self.symbol(cover.look == .blur ? "drop.halffull" : "rectangle.fill", in: look)
        Self.symbol("trash", in: remove)
        NSColor.white.withAlphaComponent(0.2).setFill()
        for x in [look.minX, remove.minX] { NSRect(x: x, y: whole.minY + 6, width: 1, height: whole.height - 12).fill() }
    }

    private static func symbol(_ name: String, in r: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        image.draw(in: NSRect(x: r.midX - image.size.width / 2, y: r.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height))
    }

    // MARK: Zeiger

    override func resetCursorRects() {
        MainActor.assumeIsolated {
            if let (_, r) = selected {
                for (_, b) in barRects(for: r) { addCursorRect(b, cursor: .pointingHand) }
                addCursorRect(r.intersection(videoRect), cursor: .openHand)
            }
            addCursorRect(videoRect, cursor: .crosshair)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshCursor()
    }

    private var cursorRects: [NSRect] = []

    /// Zeigerformen neu, sobald sich die Lage des Bilds oder des gewählten Bereichs ändert
    func refreshCursor() {
        MainActor.assumeIsolated {
            let rects = [videoRect, selected?.rect ?? .zero]
            guard rects != cursorRects else { return }
            cursorRects = rects
            window?.invalidateCursorRects(for: self)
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
