import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - Modell

/// Schneiden und Exportieren einer Aufnahme: Stellen herausnehmen, Lautstärke je Tonquelle, dann als Video
/// (MP4/MOV, Auflösung, Qualität) oder nur als Ton (M4A/WAV) exportieren. Das Original bleibt unverändert.
/// Direkt nach der Aufnahme ist das Original eine Vorlage im Arbeitsordner (`isDraft`), bis exportiert oder gesichert ist.
@MainActor
final class VideoEditModel: ObservableObject {
    struct Source: Identifiable {
        let id: Int
        let name: String
        let track: AVAssetTrack
        var volume: Float = 1
        var compositionTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    }

    let url: URL
    let asset: AVURLAsset
    /// Vorlage direkt nach der Aufnahme (liegt im Arbeitsordner) – Exporte landen im Zielordner
    let isDraft: Bool
    let recordedAt: Date
    let player = AVPlayer()
    @Published var duration: Double = 0
    @Published var current: Double = 0
    @Published var playing = false
    @Published var removed: [ClosedRange<Double>] = []
    @Published var selection: ClosedRange<Double>?
    @Published var sources: [Source] = []
    @Published var thumbnails: [CGImage] = []
    @Published var exportProgress: Double?
    @Published var message: String?
    @Published var loaded = false
    @Published var options = ExportOptions()
    @Published var naturalSize = CGSize.zero
    @Published var exported: [URL] = []
    private var undoStack: [[ClosedRange<Double>]] = []
    private var timeObserver: Any?
    private var videoTrack: AVAssetTrack?

    init(url: URL, isDraft: Bool = false) {
        self.url = url
        self.asset = AVURLAsset(url: url)
        self.isDraft = isDraft
        self.recordedAt = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
    }

    var hasChanges: Bool { !removed.isEmpty || sources.contains { $0.volume != 1 } }
    var canUndo: Bool { !undoStack.isEmpty }
    var keptDuration: Double { duration - removed.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }

    func load() async {
        do {
            let d = try await asset.load(.duration).seconds
            let tracks = try await asset.load(.tracks)
            let audio = tracks.filter { $0.mediaType == .audio }
            videoTrack = tracks.first { $0.mediaType == .video }
            if let videoTrack { naturalSize = try await videoTrack.load(.naturalSize) }
            // Nimble-Aufnahme: nach der gemischten Spur folgen die getrennten Quellen (ausgeschaltet).
            // Mikrofon ist einkanalig, Systemton zweikanalig.
            var list: [Source] = []
            var enabled: [Bool] = []
            for track in audio { enabled.append(try await track.load(.isEnabled)) }
            if audio.count >= 3, enabled.first == true, !enabled.dropFirst().contains(true) {
                for (i, track) in audio.dropFirst().enumerated() {
                    let format = try await track.load(.formatDescriptions).first
                    let channels = format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 2
                    list.append(Source(id: i, name: channels == 1 ? "Mikrofon" : "Systemton", track: track))
                }
            } else if let first = audio.first {
                list.append(Source(id: 0, name: "Ton", track: first))
            }
            duration = d
            sources = list
            try await buildPreview()
            loaded = true
            await loadThumbnails()
        } catch {
            message = "Die Aufnahme lässt sich nicht öffnen: \(error.localizedDescription)"
        }
    }

    /// Vorschau: ganzes Video, alle Tonquellen gleichzeitig (Lautstärke live regelbar)
    private func buildPreview() async throws {
        guard let videoTrack else { throw RecorderError.message("Kein Bild in der Datei.") }
        let comp = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
        let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        try v?.insertTimeRange(range, of: videoTrack, at: .zero)
        v?.preferredTransform = try await videoTrack.load(.preferredTransform)
        for i in sources.indices {
            let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            let r = try await sources[i].track.load(.timeRange)
            try a?.insertTimeRange(CMTimeRange(start: r.start, duration: min(r.duration, range.duration)), of: sources[i].track, at: r.start)
            sources[i].compositionTrackID = a?.trackID ?? kCMPersistentTrackID_Invalid
        }
        let item = AVPlayerItem(asset: comp)
        item.audioMix = audioMix(for: comp)
        player.replaceCurrentItem(with: item)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(time.seconds) }
        }
    }

    private func audioMix(for asset: AVAsset) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = sources.compactMap { s in
            guard let track = (asset as? AVComposition)?.track(withTrackID: s.compositionTrackID) else { return nil }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(s.volume, at: .zero)
            return p
        }
        return mix
    }

    func setVolume(_ volume: Float, for id: Int) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].volume = volume
        if let item = player.currentItem { item.audioMix = audioMix(for: item.asset) }
    }

    private func loadThumbnails() async {
        guard duration > 0 else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = CGSize(width: 240, height: 135)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let count = 14
        let times = (0..<count).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600) }
        var images: [CGImage] = []
        for await result in gen.images(for: times) {
            if let image = try? result.image { images.append(image) }
        }
        thumbnails = images
    }

    // MARK: Abspielen

    /// Herausgeschnittene Stellen beim Abspielen überspringen
    private func playerMoved(_ t: Double) {
        current = t
        if playing, let r = removed.first(where: { $0.contains(t) && t < $0.upperBound - 0.01 }) {
            seek(to: r.upperBound)
        }
        if playing && player.rate == 0 { playing = false }
    }

    func togglePlay() {
        if playing {
            player.pause()
            playing = false
        } else {
            if current >= duration - 0.05 { seek(to: 0) }
            player.play()
            playing = true
        }
    }

    func seek(to t: Double) {
        let clamped = min(max(t, 0), duration)
        current = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ seconds: Double) { seek(to: current + seconds) }

    // MARK: Schneiden

    func markStart() {
        let end = max(selection?.upperBound ?? duration, current + 0.1)
        selection = current...min(end, duration)
    }

    func markEnd() {
        let start = min(selection?.lowerBound ?? 0, current - 0.1)
        selection = max(start, 0)...current
    }

    func removeSelection() {
        guard let sel = selection, sel.upperBound - sel.lowerBound > 0.05 else { return }
        undoStack.append(removed)
        removed = Self.merge(removed + [sel])
        selection = nil
        if keptDuration < 0.2 {   // nie alles wegschneiden
            removed = undoStack.removeLast()
            message = "Es muss etwas übrig bleiben."
            return
        }
        seek(to: sel.lowerBound)
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        removed = last
    }

    nonisolated static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<Double>] = []
        for r in sorted {
            if let last = out.last, r.lowerBound <= last.upperBound + 0.01 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Stücke, die bleiben (Sekunden)
    nonisolated static func kept(duration: Double, removed: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var start = 0.0
        for r in merge(removed) {
            if r.lowerBound - start > 0.01 { out.append(start...r.lowerBound) }
            start = max(start, r.upperBound)
        }
        if duration - start > 0.01 { out.append(start...duration) }
        return out
    }

    // MARK: Exportieren

    var hasAudio: Bool { sources.contains { $0.volume > 0.001 } }

    var estimatedSize: String {
        let bytes = options.estimatedBytes(natural: naturalSize, seconds: keptDuration, hasAudio: hasAudio)
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Zieldatei: nach der Aufnahme wie macOS benannt im Zielordner, sonst „… (bearbeitet)“ neben dem Original
    private func targetURL() -> URL {
        let ext = options.format.rawValue
        if isDraft {
            return RecordingFiles.targetURL(in: RecordingFiles.targetFolder(DockStore.shared.config.recorder), date: recordedAt, ext: ext)
        }
        let base = url.deletingPathExtension().lastPathComponent
        return RecordingFiles.uniqueURL(url.deletingLastPathComponent().appendingPathComponent("\(base) (bearbeitet).\(ext)"))
    }

    func export() {
        guard exportProgress == nil else { return }
        if !options.format.isVideo && !hasAudio {
            message = "Kein Ton zum Exportieren – Mikrofon oder Systemton lauter stellen."
            return
        }
        player.pause()
        playing = false
        let target = targetURL()
        exportProgress = 0
        Task {
            do {
                let (comp, mix) = try await composition()
                try await RecordingExport.run(composition: comp, audioMix: mix, options: options, to: target) { [weak self] p in
                    Task { @MainActor in self?.exportProgress = p }
                }
                exportProgress = nil
                exported.append(target)
                message = nil
                if options.format.isVideo { NotificationCenter.default.post(name: .nimbleVideoSaved, object: target) }
            } catch {
                exportProgress = nil
                try? FileManager.default.removeItem(at: target)
                message = "Export fehlgeschlagen: \(error.localizedDescription)"
            }
        }
    }

    /// Behaltene Stücke aneinander, Tonquellen mit ihrer Lautstärke (stumme fallen weg)
    private func composition() async throws -> (AVComposition, AVAudioMix?) {
        let comp = AVMutableComposition()
        var v: AVMutableCompositionTrack?
        if let videoTrack {
            v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            v?.preferredTransform = try await videoTrack.load(.preferredTransform)
        }
        var audioTracks: [(AVMutableCompositionTrack, AVAssetTrack, Float)] = []
        for s in sources where s.volume > 0.001 {
            if let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                audioTracks.append((a, s.track, s.volume))
            }
        }
        var at = CMTime.zero
        for piece in Self.kept(duration: duration, removed: removed) {
            let range = CMTimeRange(start: CMTime(seconds: piece.lowerBound, preferredTimescale: 600),
                                    end: CMTime(seconds: piece.upperBound, preferredTimescale: 600))
            if let v, let videoTrack {
                let available = try await videoTrack.load(.timeRange)
                let r = range.intersection(available)
                if r.duration > .zero { try v.insertTimeRange(r, of: videoTrack, at: at + (r.start - range.start)) }
            }
            for (track, source, _) in audioTracks {
                let available = try await source.load(.timeRange)
                let r = range.intersection(available)
                if r.duration > .zero { try track.insertTimeRange(r, of: source, at: at + (r.start - range.start)) }
            }
            at = at + range.duration
        }
        guard !audioTracks.isEmpty else { return (comp, nil) }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { track, _, volume in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(volume, at: .zero)
            return p
        }
        return (comp, mix)
    }

    /// Vorlage unverändert in den Zielordner legen (Originalqualität, alle Spuren)
    func keepOriginal() -> URL? {
        let target = RecordingFiles.targetURL(in: RecordingFiles.targetFolder(DockStore.shared.config.recorder), date: recordedAt)
        do {
            try FileManager.default.moveItem(at: url, to: target)
            NotificationCenter.default.post(name: .nimbleVideoSaved, object: target)
            return target
        } catch {
            message = "Sichern fehlgeschlagen: \(error.localizedDescription)"
            return nil
        }
    }

    func close() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
    }
}

// MARK: - Fenster

@MainActor
final class VideoEditorWindow: NSWindow, NSWindowDelegate {
    private static var open: [VideoEditorWindow] = []
    let model: VideoEditModel
    private var keyMonitor: Any?

    /// `isDraft`: frische Aufnahme aus dem Arbeitsordner – beim Schließen ohne Export wird nachgefragt
    static func open(_ url: URL, isDraft: Bool = false) {
        if let existing = open.first(where: { $0.model.url == url }) {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = VideoEditorWindow(url: url, isDraft: isDraft)
        open.append(w)
        NSApp.activate(ignoringOtherApps: true)
        w.center()
        w.makeKeyAndOrderFront(nil)
    }

    /// Menü „Aufnahme bearbeiten …“: Video auswählen
    static func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.directoryURL = RecordingFiles.targetFolder(DockStore.shared.config.recorder)
        panel.prompt = "Bearbeiten"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Vorlagen, die gerade in einem Fenster offen sind (das Wiederherstellen lässt sie in Ruhe)
    static var openDrafts: Set<URL> { Set(open.filter(\.model.isDraft).map(\.model.url)) }

    init(url: URL, isDraft: Bool) {
        model = VideoEditModel(url: url, isDraft: isDraft)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        title = isDraft ? "Neue Aufnahme – bearbeiten und exportieren" : "Bearbeiten – \(url.deletingPathExtension().lastPathComponent)"
        minSize = NSSize(width: 900, height: 560)
        isReleasedWhenClosed = false
        delegate = self
        contentView = NSHostingView(rootView: VideoEditorView(model: model))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self, event.window === self else { return event }
                return self.handle(event) ? nil : event
            }
        }
        Task { await model.load() }
    }

    /// Tasten: Leertaste spielt, I/O markieren, ⌫ schneidet, ⌘Z zurück, ←/→ springen, ⌘S sichert, esc hebt Markierung auf
    private func handle(_ event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        switch (event.keyCode, cmd) {
        case (49, false): model.togglePlay()
        case (51, false), (117, false): model.removeSelection()
        case (6, true): model.undo()
        case (14, true): model.export()   // ⌘E
        case (34, false): model.markStart()
        case (31, false): model.markEnd()
        case (123, false): model.step(shift ? -5 : -1)
        case (124, false): model.step(shift ? 5 : 1)
        case (53, false): model.selection = nil
        default: return false
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.exportProgress != nil { return false }
        if model.isDraft {
            // Schon exportiert: Vorlage wird nicht mehr gebraucht
            if !model.exported.isEmpty { return true }
            let a = NSAlert()
            a.messageText = "Aufnahme noch nicht exportiert"
            a.informativeText = "„Original sichern“ legt die Aufnahme unverändert in Originalqualität in deinen Ordner. „Verwerfen“ löscht sie."
            a.addButton(withTitle: "Original sichern")
            a.addButton(withTitle: "Weiter bearbeiten")
            a.addButton(withTitle: "Verwerfen")
            switch a.runModal() {
            case .alertFirstButtonReturn:
                model.close()   // Datei freigeben, dann verschieben
                guard let saved = model.keepOriginal() else { return false }
                NSWorkspace.shared.activateFileViewerSelecting([saved])
                keptOriginal = true
                return true
            case .alertThirdButtonReturn:
                return true
            default:
                return false
            }
        }
        guard model.hasChanges, model.exported.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "Änderungen verwerfen?"
        a.informativeText = "Die Schnitte sind noch nicht exportiert. Das Original bleibt in jedem Fall erhalten."
        a.addButton(withTitle: "Verwerfen")
        a.addButton(withTitle: "Weiter bearbeiten")
        return a.runModal() == .alertFirstButtonReturn
    }

    private var keptOriginal = false

    func windowWillClose(_ notification: Notification) {
        cleanup()
        // Vorlage aus dem Arbeitsordner entfernen (exportiert, verworfen oder schon verschoben)
        if model.isDraft && !keptOriginal { try? FileManager.default.removeItem(at: model.url) }
    }


    private func cleanup() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.close()
        Self.open.removeAll { $0 === self }
    }
}

// MARK: - Ansicht

struct VideoEditorView: View {
    @ObservedObject var model: VideoEditModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PlayerView(player: model.player)
                    .background(Color.black)
                VStack(spacing: 10) {
                    TimelineRepresentable(model: model)
                        .frame(height: 66)
                    controls
                }
                .padding(14)
            }
            Divider()
            ExportSidebar(model: model)
                .frame(width: 270)
        }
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
                    Text("Wird exportiert …").font(.headline)
                    ProgressView(value: p).frame(width: 260)
                    Text("\(Int(p * 100)) %").monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(22)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { model.togglePlay() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .help("Abspielen/Anhalten (Leertaste)")
            Text("\(RecordingFiles.clock(model.current)) / \(RecordingFiles.clock(model.duration))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if !model.removed.isEmpty {
                Text("→ \(RecordingFiles.clock(model.keptDuration))")
                    .monospacedDigit()
                    .help("Länge nach dem Schneiden")
            }
            Spacer(minLength: 8)
            Button("Anfang (I)") { model.markStart() }
            Button("Ende (O)") { model.markEnd() }
            Button { model.removeSelection() } label: { Label("Schneiden", systemImage: "scissors") }
                .disabled(model.selection == nil)
                .help("Markierte Stelle entfernen (⌫)")
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .help("Rückgängig (⌘Z)")
        }
        .controlSize(.regular)
    }
}

/// Rechte Spalte: Ton regeln, Format, Auflösung, Qualität, geschätzte Größe, Exportieren
struct ExportSidebar: View {
    @ObservedObject var model: VideoEditModel

    private var options: Binding<ExportOptions> { $model.options }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exportieren").font(.title3.weight(.semibold))

            section("Ton") {
                if model.sources.isEmpty {
                    Text("Kein Ton aufgenommen").foregroundStyle(.secondary)
                }
                ForEach(model.sources) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Button {
                                model.setVolume(s.volume > 0.001 ? 0 : 1, for: s.id)
                            } label: {
                                Image(systemName: s.volume > 0.001 ? (s.name == "Mikrofon" ? "mic.fill" : "speaker.wave.2.fill")
                                                                   : (s.name == "Mikrofon" ? "mic.slash" : "speaker.slash"))
                                    .frame(width: 18)
                            }
                            .buttonStyle(.borderless)
                            .help(s.volume > 0.001 ? "\(s.name) stumm schalten" : "\(s.name) wieder einschalten")
                            Text(s.name)
                            Spacer()
                            Text("\(Int(s.volume * 100)) %").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(get: { Double(s.volume) }, set: { model.setVolume(Float($0), for: s.id) }), in: 0...1.5)
                            .controlSize(.small)
                    }
                }
                if model.sources.count > 1 {
                    Hint("Eine Quelle stumm schalten, um z. B. nur deine Stimme zu exportieren.")
                }
            }

            section("Format") {
                Picker("", selection: options.format) {
                    ForEach(ExportOptions.Format.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if !model.options.format.isVideo {
                    Hint(model.options.format == .m4a ? "M4A spielt überall (auch Windows und Handy) und ist kleiner als MP3 bei gleicher Qualität."
                                                      : "WAV ist unkomprimiert – ideal zum Weiterbearbeiten, aber groß.")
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
                Text("Länge \(RecordingFiles.clock(model.keptDuration)) · etwa \(model.estimatedSize)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button {
                    model.export()
                } label: {
                    Label(model.options.format.isVideo ? "Video exportieren" : "Ton exportieren", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.loaded || model.exportProgress != nil)
                .help("Als neue Datei in deinen Ordner – das Original bleibt (⌘E)")
                ForEach(model.exported, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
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

struct TimelineRepresentable: NSViewRepresentable {
    @ObservedObject var model: VideoEditModel
    func makeNSView(context: Context) -> TimelineView { TimelineView(model: model) }
    func updateNSView(_ nsView: TimelineView, context: Context) {
        nsView.needsDisplay = true
        nsView.window?.invalidateCursorRects(for: nsView)   // Zeiger passt sich der Markierung an
    }
}

/// Zeitleiste: Vorschaubilder, herausgeschnittene Stellen (rot), Markierung (gelb), Abspielkopf.
/// Klicken springt, Ziehen markiert, Ziehen am Rand der Markierung ändert sie, Ziehen in der Markierung verschiebt sie.
final class TimelineView: NSView {
    private let model: VideoEditModel
    private var dragStart: Double?
    private var dragEdge: Bool? // true = Ende, false = Anfang
    /// Verschieben: Startpunkt (x in Punkten, Zeit) und Markierung beim Greifen
    private var moveFrom: (x: CGFloat, t: Double, sel: ClosedRange<Double>)?
    private var moved = false

    init(model: VideoEditModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var strip: NSRect { bounds.insetBy(dx: 0, dy: 8) }

    @MainActor private func x(_ t: Double) -> CGFloat {
        guard model.duration > 0 else { return strip.minX }
        return strip.minX + CGFloat(t / model.duration) * strip.width
    }

    @MainActor private func time(_ x: CGFloat) -> Double {
        guard strip.width > 0 else { return 0 }
        return min(max(Double((x - strip.minX) / strip.width) * model.duration, 0), model.duration)
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            let r = strip
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).addClip()
            if let ctx = NSGraphicsContext.current?.cgContext, !model.thumbnails.isEmpty {
                let w = r.width / CGFloat(model.thumbnails.count)
                for (i, image) in model.thumbnails.enumerated() {
                    let cell = NSRect(x: r.minX + CGFloat(i) * w, y: r.minY, width: w, height: r.height)
                    let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
                    let iw = max(w, r.height * aspect)
                    ctx.saveGState()
                    ctx.clip(to: cell)
                    ctx.translateBy(x: 0, y: cell.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(image, in: CGRect(x: cell.midX - iw / 2, y: 0, width: iw, height: cell.height))
                    ctx.restoreGState()
                }
            }
            for cut in model.removed {
                let band = NSRect(x: x(cut.lowerBound), y: r.minY, width: max(2, x(cut.upperBound) - x(cut.lowerBound)), height: r.height)
                NSColor.black.withAlphaComponent(0.6).setFill()
                band.fill()
                NSColor.systemRed.withAlphaComponent(0.55).setFill()
                band.fill()
                NSColor.systemRed.setStroke()
                let line = NSBezierPath()
                var sx = band.minX - band.height
                while sx < band.maxX {
                    line.move(to: NSPoint(x: sx, y: band.maxY))
                    line.line(to: NSPoint(x: sx + band.height, y: band.minY))
                    sx += 8
                }
                line.lineWidth = 1
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: band).addClip()
                line.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
            if let sel = model.selection {
                let band = NSRect(x: x(sel.lowerBound), y: r.minY - 3, width: max(2, x(sel.upperBound) - x(sel.lowerBound)), height: r.height + 6)
                NSColor.systemYellow.withAlphaComponent(0.28).setFill()
                band.fill()
                NSColor.systemYellow.setStroke()
                let path = NSBezierPath(roundedRect: band, xRadius: 3, yRadius: 3)
                path.lineWidth = 2
                path.stroke()
            }
            // Abspielkopf: weiß mit dunklem Rand, auf hellen und dunklen Bildern sichtbar
            let px = x(model.current)
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSRect(x: px - 2, y: bounds.minY, width: 4, height: bounds.height).fill()
            NSColor.white.setFill()
            NSRect(x: px - 1, y: bounds.minY, width: 2, height: bounds.height).fill()
            let knob = NSBezierPath(ovalIn: NSRect(x: px - 6, y: bounds.minY, width: 12, height: 12))
            knob.fill()
            NSColor.black.withAlphaComponent(0.5).setStroke()
            knob.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            let p = convert(event.locationInWindow, from: nil)
            let t = time(p.x)
            if let sel = model.selection {
                if abs(x(sel.lowerBound) - p.x) < 6 { dragEdge = false; return }
                if abs(x(sel.upperBound) - p.x) < 6 { dragEdge = true; return }
                if sel.contains(t) { moveFrom = (p.x, t, sel); moved = false; return }
            }
            dragStart = t
            model.selection = nil
            model.seek(to: t)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated {
            let p = convert(event.locationInWindow, from: nil)
            let t = time(p.x)
            if let m = moveFrom {
                // Erst ab ein paar Punkten Weg verschieben – ein Klick mit leichtem Zittern springt nur
                guard moved || abs(p.x - m.x) >= 3 else { return }
                moved = true
                NSCursor.closedHand.set()
                let length = m.sel.upperBound - m.sel.lowerBound
                let start = min(max(m.sel.lowerBound + t - m.t, 0), max(model.duration - length, 0))
                model.selection = start...(start + length)
                model.seek(to: start)
            } else if let edge = dragEdge, let sel = model.selection {
                model.selection = edge ? sel.lowerBound...max(t, sel.lowerBound + 0.05) : min(t, sel.upperBound - 0.05)...sel.upperBound
                model.seek(to: t)
            } else if let start = dragStart {
                model.selection = min(start, t)...max(start, t)
                model.seek(to: t)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated {
            // Klick in die Markierung ohne Ziehen: dorthin springen, Markierung bleibt
            if moveFrom != nil, !moved { model.seek(to: time(convert(event.locationInWindow, from: nil).x)) }
            if let sel = model.selection, sel.upperBound - sel.lowerBound < 0.05 { model.selection = nil }
            dragStart = nil
            dragEdge = nil
            moveFrom = nil
            moved = false
            window?.invalidateCursorRects(for: self)
        }
    }

    /// Zeiger: Hand in der Markierung (verschieben), Pfeile an ihren Rändern, sonst Textzeiger
    override func resetCursorRects() {
        MainActor.assumeIsolated {
            guard let sel = model.selection else { addCursorRect(bounds, cursor: .iBeam); return }
            // Bereiche dürfen sich nicht überlappen (sonst ist offen, welcher Zeiger gilt)
            let a = x(sel.lowerBound), b = x(sel.upperBound)
            func band(_ from: CGFloat, _ to: CGFloat) -> NSRect {
                NSRect(x: from, y: bounds.minY, width: max(0, to - from), height: bounds.height)
            }
            addCursorRect(band(bounds.minX, a - 6), cursor: .iBeam)
            addCursorRect(band(b + 6, bounds.maxX), cursor: .iBeam)
            if b - a > 12 {
                addCursorRect(band(a + 6, b - 6), cursor: .openHand)
                addCursorRect(band(a - 6, a + 6), cursor: .resizeLeftRight)
                addCursorRect(band(b - 6, b + 6), cursor: .resizeLeftRight)
            } else {
                addCursorRect(band(a - 6, b + 6), cursor: .resizeLeftRight)
            }
        }
    }
}
