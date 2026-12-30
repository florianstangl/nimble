import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - Modell

/// Bereich, der gerade der Maus folgt (solange gehalten wird)
struct CoverFollow {
    let cover: Cover
    /// Originalzeit und Ergebniszeit, an der das Halten begann
    let start: Double
    let startOutput: Double
    /// Aktuelle Mitte 0…1
    var center: (x: Double, y: Double)
    var points: [Cover.Point]
}

/// Schneiden und Exportieren einer Aufnahme. Die Zeitleiste zeigt das Ergebnis: Bild oben, darunter jede Tonquelle
/// mit Wellenform. „S“ schneidet an der Abspielposition in allen Spuren. Ein Klick wählt den Teil genau der
/// angeklickten Spur: Bild → ⌫ nimmt den Teil ganz heraus (Bild und Ton), „Standbild“ hält nur das Bild an;
/// Ton → ⌫ macht nur diese Tonspur dort still, das Bild läuft weiter.
/// Export als Video (MP4/MOV, Auflösung, Qualität) oder nur Ton (M4A/WAV). Das Original bleibt unverändert.
/// Direkt nach der Aufnahme ist das Original eine Vorlage im Arbeitsordner (`isDraft`), bis exportiert ist.
/// Wurde ohne Zeiger aufgenommen (`pointer`), zeichnen Vorschau und Export ihn ein: Pfeil, Zeigepunkt oder keiner.
@MainActor
final class VideoEditModel: ObservableObject {
    struct Source: Identifiable {
        let id: Int
        let name: String
        let track: AVAssetTrack
        var volume: Float = 1
        var compositionTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
        var isMic: Bool { name == "Mikrofon" }
        var symbol: String { isMic ? "mic.fill" : "speaker.wave.2.fill" }
    }

    /// Ausgewählter Teil einer Spur (Originalzeit)
    struct Selection: Equatable {
        var lane: Int
        var range: ClosedRange<Double>
        /// Bild: Löschen nimmt den Teil ganz heraus (Bild und Ton) – das Ergebnis wird kürzer
        var isVideo: Bool { lane == EditState.video }
    }

    struct Thumb {
        let time: Double
        let image: CGImage
    }

    let url: URL
    let asset: AVURLAsset
    /// Vorlage direkt nach der Aufnahme (liegt im Arbeitsordner) – Exporte landen im Zielordner
    let isDraft: Bool
    let recordedAt: Date
    let player = AVPlayer()
    @Published var duration: Double = 0
    /// Abspielposition im Ergebnis
    @Published var current: Double = 0
    @Published var playing = false
    @Published private(set) var state = EditState()
    @Published private(set) var timeline = EditTimeline(duration: 0, state: EditState())
    @Published var selection: Selection? {
        didSet { if selection != nil { selectedCoverID = nil } }
    }
    /// Ausgewählter verdeckter Bereich (Unschärfe) – immer nur entweder ein Teil oder ein Bereich
    @Published var selectedCoverID: UUID? {
        didSet { if selectedCoverID != nil { selection = nil } }
    }
    /// Der Bereich, der gerade der Maus folgt – die Vorschau zeigt ihn solange nicht (die Fläche darüber zeichnet ihn)
    @Published private(set) var follow: CoverFollow?
    /// Aussehen für neue Bereiche
    @Published var coverLook: Cover.Look = .blur
    /// 1 = ganze Aufnahme sichtbar
    @Published var zoom: Double = 1
    @Published var sources: [Source] = []
    @Published var thumbnails: [Thumb] = []
    /// Wellenform je Tonquelle: höchster Ausschlag je `waveRate`-tel Sekunde (Originalzeit)
    @Published var waves: [Int: [Float]] = [:]
    private(set) var waveRate: Double = 40
    @Published var exportProgress: Double?
    /// Was gerade läuft (Fortschritts-Anzeige)
    @Published var exportTitle = "Wird exportiert …"
    /// Sprache des Transkripts
    @Published var transcriptLanguage = Transcript.savedLanguage {
        didSet { Transcript.savedLanguage = transcriptLanguage }
    }
    private var exportTask: Task<Void, Never>?
    @Published var message: String?
    @Published var loaded = false
    @Published var options = ExportOptions()
    @Published var naturalSize = CGSize.zero
    @Published var exported: [URL] = []
    /// Eigener Dateiname (ohne Endung); leer = Vorschlag (`suggestedName`)
    @Published var fileName = ""
    /// Mausweg (nur bei Aufnahmen ohne Zeiger) – dann zeichnen Vorschau und Export den Zeiger ein
    let pointer: PointerTrack?
    private let cursorImages: [CIImage?]
    /// Pfeil ist immer vorausgewählt
    @Published var pointerStyle: PointerStyle = .arrow {
        didSet { updatePointer() }
    }
    /// Farbe des Zeigepunkts (merkt sich Nimble für die nächste Aufnahme)
    @Published var pointerHex: String {
        didSet {
            DockStore.shared.config.recorder.pointerHex = pointerHex
            updatePointer()
        }
    }
    private var undoStack: [EditState] = []
    private var redoStack: [EditState] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var videoTrack: AVAssetTrack?
    private var videoRange = CMTimeRange.zero
    private var videoTransform = CGAffineTransform.identity
    private var sourceRanges: [Int: CMTimeRange] = [:]

    init(url: URL, isDraft: Bool = false) {
        self.url = url
        self.asset = AVURLAsset(url: url)
        self.isDraft = isDraft
        self.recordedAt = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        pointer = PointerTrack.load(for: url)
        cursorImages = pointer.map(PointerScript.images) ?? []
        pointerHex = DockStore.shared.config.recorder.pointerHex
    }

    var hasChanges: Bool { state.changesResult || sources.contains { $0.volume != 1 } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// Länge des Ergebnisses
    var keptDuration: Double { timeline.length }
    /// Alle Spuren: Bild, dann die Tonquellen
    var lanes: [Int] { [EditState.video] + sources.map(\.id) }
    /// Größte Vergrößerung: etwa zwei Sekunden über die ganze Breite
    var maxZoom: Double { max(1, timeline.length / 2) }

    func load() async {
        do {
            let d = try await asset.load(.duration).seconds
            let tracks = try await asset.load(.tracks)
            let audio = tracks.filter { $0.mediaType == .audio }
            videoTrack = tracks.first { $0.mediaType == .video }
            if let videoTrack {
                naturalSize = try await videoTrack.load(.naturalSize)
                videoRange = try await videoTrack.load(.timeRange)
                videoTransform = try await videoTrack.load(.preferredTransform)
            }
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
            for s in list { sourceRanges[s.id] = try await s.track.load(.timeRange) }
            guard videoTrack != nil else { throw RecorderError.message("Kein Bild in der Datei.") }
            duration = d
            sources = list
            timeline = EditTimeline(duration: d, state: state)
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.playerMoved(time.seconds) }
            }
            // Am Ende meldet sich der Zeit-Beobachter nicht mehr – ohne das hier bliebe der Knopf auf „Pause“
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
                let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, let now = self.player.currentItem, item == ObjectIdentifier(now), self.follow == nil else { return }
                    self.playing = false
                    self.current = self.timeline.length
                }
            }
            rebuild(keepSource: 0)
            loaded = true
            loadWaves()
            await loadThumbnails()
        } catch {
            message = "Die Aufnahme lässt sich nicht öffnen: \(error.localizedDescription)"
        }
    }

    // MARK: Zusammenstellung (Vorschau und Export)

    /// Ergebnis als Zusammenstellung: behaltene Stücke hintereinander, jede Tonquelle ohne ihre stillen Stellen.
    /// `includeSilent`: auch stumm geregelte Quellen (Vorschau – dort ist die Lautstärke live regelbar).
    private func makeComposition(includeSilent: Bool) throws -> (AVMutableComposition, [Int: CMPersistentTrackID]) {
        let comp = AVMutableComposition()
        let tl = timeline
        if let videoTrack, let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            v.preferredTransform = videoTransform
            for (i, p) in tl.pieces.enumerated() {
                // Standbild-Stellen: ein Bild auf die ganze Länge gedehnt, dazwischen das Video wie aufgenommen
                var parts = EditMath.subtract(p, minus: state.frozen).map { (range: $0, still: false) }
                for f in state.frozen {
                    let lo = max(f.lowerBound, p.lowerBound), hi = min(f.upperBound, p.upperBound)
                    if hi - lo > EditMath.epsilon { parts.append((lo...hi, true)) }
                }
                for part in parts.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                    let at = tl.starts[i] + part.range.lowerBound - p.lowerBound
                    if part.still {
                        try Self.insertStill(part.range, at: at, of: videoTrack, available: videoRange, into: v)
                    } else {
                        try Self.insert(part.range, at: at, of: videoTrack, available: videoRange, into: v)
                    }
                }
            }
        }
        var ids: [Int: CMPersistentTrackID] = [:]
        for s in sources where includeSilent || s.volume > 0.001 {
            guard let available = sourceRanges[s.id],
                  let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            for part in tl.audible(lane: s.id) {
                try Self.insert(part.source, at: part.at, of: s.track, available: available, into: a)
            }
            if a.segments.isEmpty {
                comp.removeTrack(a)   // ganz still: Spur weglassen
            } else {
                ids[s.id] = a.trackID
            }
        }
        return (comp, ids)
    }

    private static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }

    /// Originalstück `r` an Ergebniszeit `at` einsetzen (nur der Teil, den die Spur wirklich hat)
    private static func insert(_ r: ClosedRange<Double>, at: Double, of track: AVAssetTrack, available: CMTimeRange,
                               into target: AVMutableCompositionTrack) throws {
        let wanted = CMTimeRange(start: time(r.lowerBound), end: time(r.upperBound))
        let range = wanted.intersection(available)
        guard range.duration.seconds > 0.001 else { return }
        try target.insertTimeRange(range, of: track, at: time(at) + (range.start - wanted.start))
    }

    /// Erstes Bild von `r` auf die ganze Länge von `r` dehnen (Standbild)
    private static func insertStill(_ r: ClosedRange<Double>, at: Double, of track: AVAssetTrack, available: CMTimeRange,
                                    into target: AVMutableCompositionTrack) throws {
        // Genau das eine Bild, das an der Stelle zu sehen ist: Bildschirmaufnahmen haben unregelmäßige Bildzeiten,
        // ein festes Stück (z. B. 1/30 s) enthält oft zwei Bilder – gedehnt wechselt das „Standbild“ dann mittendrin.
        var frame = CMTimeRange(start: time(r.lowerBound), duration: CMTime(value: 1, timescale: 1000))
        if track.canProvideSampleCursors, let c = track.makeSampleCursor(presentationTimeStamp: time(r.lowerBound)),
           c.currentSampleDuration.isValid, c.currentSampleDuration.seconds > 0 {
            let sample = CMTimeRange(start: c.presentationTimeStamp, duration: c.currentSampleDuration)
            let fromHere = sample.intersection(CMTimeRange(start: time(r.lowerBound), end: sample.end))
            if fromHere.duration.seconds > 0.0001 { frame = fromHere }
        }
        frame = frame.intersection(available)
        guard frame.duration.seconds > 0.0001 else { return }
        let start = time(at)
        try target.insertTimeRange(frame, of: track, at: start)
        target.scaleTimeRange(CMTimeRange(start: start, duration: frame.duration), toDuration: time(r.upperBound - r.lowerBound))
    }

    // MARK: Zeiger einzeichnen

    var pointerColor: CGColor {
        (NSColor(hex: pointerHex) ?? .systemYellow).usingColorSpace(.sRGB)?.cgColor ?? CGColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)
    }

    /// Zeichner für Vorschau und Export – nil, wenn nichts einzuzeichnen ist
    private func videoComposition(for comp: AVComposition) -> AVVideoComposition? {
        let drawsPointer = pointer != nil && pointerStyle != .none
        let covers = state.covers.filter { $0.id != follow?.cover.id }
        guard drawsPointer || !state.taps.isEmpty || !covers.isEmpty, naturalSize.width > 0,
              let track = comp.tracks(withMediaType: .video).first else { return nil }
        let script = PointerScript(style: drawsPointer ? pointerStyle : .none, color: pointerColor, timeline: timeline,
                                   frozen: state.frozen, track: pointer, cursorImages: cursorImages, taps: state.taps,
                                   covers: covers, size: naturalSize)
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = PointerCompositor.self
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.renderSize = naturalSize
        vc.instructions = [PointerInstruction(timeRange: CMTimeRange(start: .zero, duration: comp.duration),
                                              trackID: track.trackID, script: script)]
        return vc
    }

    // MARK: Fingertipps

    /// Tipps, die an der Abspielposition zu sehen sind (Index in `state.taps`)
    var visibleTaps: [(index: Int, tap: EditState.Tap)] {
        let s = timeline.source(current)
        return state.taps.enumerated().filter { $0.element.visible(at: s) }.map { ($0.offset, $0.element) }
    }

    /// Halbmesser eines Tipps als Anteil der Bildbreite (zum Treffen in der Vorschau)
    var tapRadiusFraction: CGFloat {
        guard naturalSize.width > 0 else { return 0.04 }
        return PointerScript.tapRadius(for: naturalSize) / naturalSize.width
    }

    /// Tipp an der Abspielposition setzen (Ort 0…1, oben links)
    func addTap(x: Double, y: Double) {
        guard loaded, naturalSize.width > 0 else { return }
        if playing { togglePlay() }
        var next = state
        next.addTap(.init(t: timeline.source(current), x: Float(min(max(x, 0), 1)), y: Float(min(max(y, 0), 1))))
        commit(next)
    }

    func removeTap(_ index: Int) {
        guard state.taps.indices.contains(index) else { return }
        var next = state
        next.taps.remove(at: index)
        commit(next)
    }

    func moveTap(_ index: Int, x: Double, y: Double) {
        guard state.taps.indices.contains(index) else { return }
        var next = state
        next.taps[index].x = Float(min(max(x, 0), 1))
        next.taps[index].y = Float(min(max(y, 0), 1))
        commit(next)
    }

    func removeAllTaps() {
        guard !state.taps.isEmpty else { return }
        var next = state
        next.taps = []
        commit(next)
    }

    // MARK: Verdeckte Bereiche (Unschärfe)

    var selectedCover: Cover? { state.covers.first { $0.id == selectedCoverID } }

    /// Bereiche, die an der Abspielposition zu sehen sind – der oberste zuletzt
    var visibleCovers: [Cover] {
        let s = timeline.source(current)
        return state.covers.filter { $0.visible(at: s) }
    }

    /// Neuer Bereich ab der Abspielposition (Lage 0…1, oben links); gilt erst einmal `Cover.defaultDuration`
    func addCover(_ r: CGRect) {
        guard loaded, naturalSize.width > 0, timeline.length > 0 else { return }
        if playing { togglePlay() }
        // Ganz am Ende bliebe kein Platz – dann beginnt er etwas früher
        let from = min(current, max(0, timeline.length - 0.5))
        let a = timeline.source(from), b = timeline.source(min(from + Cover.defaultDuration, timeline.length))
        let cover = Cover(range: a...max(b, a + Cover.minDuration), width: r.width, height: r.height,
                          path: [.init(t: a, x: r.midX, y: r.midY)], look: coverLook)
        var next = state
        next.covers.append(cover)
        commit(next)
        selectedCoverID = cover.id
    }

    func changeCover(_ id: UUID, _ change: (inout Cover) -> Void) {
        guard let i = state.covers.firstIndex(where: { $0.id == id }) else { return }
        var next = state
        change(&next.covers[i])
        commit(next)
    }

    /// Aussehen des ausgewählten Bereichs – und aller, die danach kommen
    func setCoverLook(_ look: Cover.Look) {
        coverLook = look
        if let id = selectedCoverID { changeCover(id) { $0.look = look } }
    }

    func removeCover(_ id: UUID) {
        var next = state
        next.covers.removeAll { $0.id == id }
        if selectedCoverID == id { selectedCoverID = nil }
        commit(next)
    }

    func removeAllCovers() {
        var next = state
        next.covers = []
        selectedCoverID = nil
        commit(next)
    }

    // MARK: Bereich in der Zeitleiste kürzen/verlängern

    private var coverEditStart: EditState?

    func beginCoverEdit(_ id: UUID) {
        selectedCoverID = id
        coverEditStart = state
    }

    /// Während des Ziehens: Anfang oder Ende an Originalzeit `s` (ohne Neuzeichnen der Vorschau)
    func updateCover(_ id: UUID, start: Bool, to s: Double) {
        guard let i = state.covers.firstIndex(where: { $0.id == id }) else { return }
        let r = state.covers[i].range
        state.covers[i].range = start
            ? min(max(s, 0), r.upperBound - Cover.minDuration)...r.upperBound
            : r.lowerBound...max(min(s, duration), r.lowerBound + Cover.minDuration)
    }

    func endCoverEdit() {
        guard let start = coverEditStart else { return }
        coverEditStart = nil
        guard start != state else { return }
        undoStack.append(start)
        redoStack.removeAll()
        redraw()
    }

    // MARK: Bereich der Maus nachführen

    /// Halten beginnt: Das Video läuft ab der Abspielposition, jeder Zeitpunkt merkt sich die Lage der Maus
    func beginFollow(_ id: UUID) {
        guard follow == nil, let cover = state.covers.first(where: { $0.id == id }) else { return }
        if playing { togglePlay() }
        guard current < timeline.length - 0.05 else { return }
        let s = timeline.source(current)
        let c = cover.center(at: s)
        follow = CoverFollow(cover: cover, start: s, startOutput: current, center: c, points: [.init(t: s, x: c.x, y: c.y)])
        selectedCoverID = id
        updatePointer()   // ohne diesen Bereich – man sieht, was man verdeckt
        togglePlay()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private var followTimer: Timer?

    /// Maus bewegt: neue Mitte 0…1
    func moveFollow(x: Double, y: Double) {
        follow?.center = (min(max(x, 0), 1), min(max(y, 0), 1))
    }

    private func followTick() {
        guard follow != nil else { return }
        let t = player.currentTime().seconds
        // Am Rate-Wert ablesen: `playing` zieht am Videoende nicht verlässlich nach
        guard player.rate != 0 else {
            if t >= timeline.length - 0.05 {   // Ende des Videos erreicht
                recordFollow(at: timeline.source(t))
                endFollow()
                return
            }
            // Direkt nach einem Schnitt ist die Vorschau neu und lässt den ersten Start fallen – noch einmal anstoßen
            player.play()
            playing = true
            return
        }
        recordFollow(at: timeline.source(t))
    }

    /// Lage der Maus für Originalzeit `s` festhalten (nur vorwärts)
    func recordFollow(at s: Double) {
        guard var f = follow, let last = f.points.last, s > last.t + 0.001 else { return }
        f.points.append(.init(t: s, x: f.center.x, y: f.center.y))
        follow = f
    }

    /// Loslassen: Der Bereich endet hier. Nur kurz angetippt → nichts ändern, zurück an den Anfang
    func endFollow() {
        guard let f = follow else { return }
        followTimer?.invalidate()
        followTimer = nil
        if playing { togglePlay() }
        let end = f.points.last?.t ?? f.start
        follow = nil
        guard timeline.output(end) - f.startOutput >= 0.25 else {
            updatePointer()
            seek(to: f.startOutput)
            return
        }
        current = timeline.output(end)
        updatePointer()   // Bereich wieder zeigen, auch wenn sich nichts geändert hat
        changeCover(f.cover.id) { $0.follow(f.points, from: f.start, to: end) }
    }

    /// Zeigerart oder Farbe geändert: nur den Zeichner der Vorschau tauschen
    private func updatePointer() {
        guard let item = player.currentItem, let comp = item.asset as? AVComposition else { return }
        item.videoComposition = videoComposition(for: comp)
    }

    private func audioMix(for comp: AVComposition, ids: [Int: CMPersistentTrackID]) -> AVAudioMix? {
        let params: [AVAudioMixInputParameters] = sources.compactMap { s in
            guard let id = ids[s.id], let track = comp.track(withTrackID: id) else { return nil }
            return AudioGain.parameters(track: track, volume: s.volume, spans: timeline.levelSpans(lane: s.id))
        }
        guard !params.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return mix
    }

    /// Vorschau neu zusammenstellen; die Abspielposition bleibt an derselben Stelle der Aufnahme
    private func rebuild(keepSource s: Double) {
        guard let (comp, ids) = try? makeComposition(includeSilent: true) else { return }
        for i in sources.indices { sources[i].compositionTrackID = ids[sources[i].id] ?? kCMPersistentTrackID_Invalid }
        let item = AVPlayerItem(asset: comp)
        item.audioMix = audioMix(for: comp, ids: ids)
        item.videoComposition = videoComposition(for: comp)
        player.replaceCurrentItem(with: item)
        seek(to: timeline.output(s))
        if playing { player.play() }
    }

    func setVolume(_ volume: Float, for id: Int) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].volume = volume
        refreshMix()
    }

    /// Nur die Lautstärken der Vorschau tauschen (Zusammenstellung und Abspielposition bleiben)
    private func refreshMix() {
        guard let item = player.currentItem, let comp = item.asset as? AVComposition else { return }
        var ids: [Int: CMPersistentTrackID] = [:]
        for s in sources where s.compositionTrackID != kCMPersistentTrackID_Invalid { ids[s.id] = s.compositionTrackID }
        item.audioMix = audioMix(for: comp, ids: ids)
    }

    // MARK: Vorschaubilder und Wellenform

    private func loadThumbnails() async {
        guard duration > 0 else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = CGSize(width: 200, height: 112)
        gen.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        let count = Int(min(120, max(24, duration / 1.5)))
        let times = (0..<count).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600) }
        var thumbs: [Thumb] = []
        for await result in gen.images(for: times) {
            if let image = try? result.image { thumbs.append(Thumb(time: result.requestedTime.seconds, image: image)) }
        }
        thumbnails = thumbs.sorted { $0.time < $1.time }
    }

    /// Vorschaubild, das Originalzeit `s` am nächsten liegt
    func thumbnail(at s: Double) -> CGImage? {
        guard !thumbnails.isEmpty else { return nil }
        var lo = 0, hi = thumbnails.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if thumbnails[mid].time < s { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(thumbnails[lo - 1].time - s) < abs(thumbnails[lo].time - s) { lo -= 1 }
        return thumbnails[lo].image
    }

    private func loadWaves() {
        let rate = min(50, 60_000 / max(duration, 1))
        waveRate = rate
        let asset = self.asset, duration = self.duration
        for s in sources {
            let track = s.track, id = s.id
            Task.detached(priority: .utility) {
                let peaks = Self.peaks(of: track, in: asset, duration: duration, rate: rate)
                await MainActor.run { self.waves[id] = peaks }
            }
        }
    }

    /// Höchster Ausschlag je Zeitstück einer Tonspur (einkanalig gemischt, 8 kHz reichen für die Anzeige)
    nonisolated static func peaks(of track: AVAssetTrack, in asset: AVAsset, duration: Double, rate: Double) -> [Float] {
        guard duration > 0, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let sampleRate = 8000.0
        let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { return [] }
        let count = Int(duration * rate) + 1
        var buckets = [Float](repeating: 0, count: count)
        while let sample = out.copyNextSampleBuffer() {
            let t0 = sample.presentationTimeStamp.seconds
            try? sample.withAudioBufferList { list, _ in
                guard let buffer = list.first, let data = buffer.mData else { return }
                let values = data.assumingMemoryBound(to: Float.self)
                let n = Int(buffer.mDataByteSize) / 4
                for i in 0..<n {
                    let index = Int((t0 + Double(i) / sampleRate) * rate)
                    if index >= 0 && index < count { buckets[index] = max(buckets[index], abs(values[i])) }
                }
            }
        }
        return buckets
    }

    // MARK: Abspielen

    /// Nur beim Abspielen folgt die Linie dem Player – angehalten gilt die zuletzt gesetzte Stelle
    /// (sonst überschreiben verspätete Meldungen eine gerade gesetzte Position, und „S“ schneidet daneben)
    private func playerMoved(_ t: Double) {
        let rolling = player.rate != 0
        if rolling != playing { playing = rolling }   // z. B. am Ende angekommen
        if rolling { current = min(max(t, 0), timeline.length) }
    }

    func togglePlay() {
        if playing {
            player.pause()
            playing = false
        } else {
            if current >= timeline.length - 0.05 { seek(to: 0) }
            player.play()
            playing = true
        }
    }

    func seek(to t: Double) {
        let clamped = min(max(t, 0), timeline.length)
        current = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ seconds: Double) { seek(to: current + seconds) }

    /// Zur vorigen/nächsten Naht (Schnitt, Anfang, Ende)
    func jump(forward: Bool) {
        let all = timeline.boundaries(lanes: lanes)
        let target = forward ? all.first { $0 > current + 0.02 } : all.last { $0 < current - 0.02 }
        seek(to: target ?? (forward ? timeline.length : 0))
    }

    // MARK: Schneiden

    /// An der Abspielposition alle Spuren schneiden
    func cut() {
        let s = timeline.source(current)
        var next = state
        for lane in lanes {
            guard let seg = timeline.segment(lane: lane, at: s),
                  s - seg.lowerBound > 0.03, seg.upperBound - s > 0.03 else { continue }   // nicht direkt an einer Naht
            next.cuts[lane, default: []].append(s)
            next.splitLevels(lane: lane, at: s)
        }
        selection = nil
        commit(next)
    }

    /// Teil der Spur an Ergebniszeit `o` auswählen
    func select(lane: Int, at o: Double) {
        let s = timeline.source(o)
        guard let seg = timeline.segment(lane: lane, at: s) else {
            selection = nil
            return
        }
        selection = Selection(lane: lane, range: seg)
    }

    // MARK: Lautstärke je Ton-Teil

    /// Stand vor dem Ziehen an der Lautstärke-Linie (für ⌘Z als ein Schritt)
    private var levelEditStart: EditState?

    /// Teil einer Tonspur an Originalzeit `s` samt seiner Lautstärke
    func level(lane: Int, atSource s: Double) -> AudioLevel? {
        guard lane != EditState.video, let seg = timeline.segment(lane: lane, at: s) else { return nil }
        var l = state.level(lane: lane, segment: seg)
        l.range = seg
        return l
    }

    /// Ziehen beginnt: Teil auswählen, Stand für ⌘Z merken
    func beginLevelEdit(lane: Int, segment: ClosedRange<Double>) {
        levelEditStart = state
        selection = Selection(lane: lane, range: segment)
    }

    /// Während des Ziehens: Lautstärke sofort hörbar, ohne die Vorschau neu aufzubauen
    func updateLevel(_ level: AudioLevel, lane: Int) {
        var next = state
        next.setLevel(level, lane: lane)
        guard next != state else { return }
        state = next
        timeline = EditTimeline(duration: duration, state: next)
        refreshMix()
    }

    /// Ziehen beendet: ein Schritt für ⌘Z
    func endLevelEdit() {
        guard let start = levelEditStart else { return }
        levelEditStart = nil
        guard start != state else { return }
        undoStack.append(start)
        redoStack.removeAll()
    }

    /// Einstellung für den ausgewählten Ton-Teil ändern (Menü), als eigener Schritt
    func changeSelectedLevel(_ change: (inout AudioLevel) -> Void) {
        guard let sel = selection, !sel.isVideo, var l = level(lane: sel.lane, atSource: sel.range.lowerBound + 0.001) else { return }
        change(&l)
        var next = state
        next.setLevel(l, lane: sel.lane)
        commit(next)
    }

    var selectedLevel: AudioLevel? {
        guard let sel = selection, !sel.isVideo else { return nil }
        return level(lane: sel.lane, atSource: (sel.range.lowerBound + sel.range.upperBound) / 2)
    }

    /// Ist der ausgewählte Ton-Teil schon still?
    var selectionIsMuted: Bool {
        guard let sel = selection, !sel.isVideo else { return false }
        return EditMath.covers(state.muted[sel.lane] ?? [], sel.range)
    }

    /// Steht das Bild im ausgewählten Teil schon?
    var selectionIsFrozen: Bool {
        guard let sel = selection, sel.isVideo else { return false }
        return EditMath.covers(state.frozen, sel.range)
    }


    /// ⌫: Bild-Teil fällt ganz weg (Bild und Ton), Ton-Teil wird nur in dieser Tonspur still
    func deleteSelection() {
        guard let sel = selection else { return }
        var next = state
        if sel.isVideo {
            next.removed = EditMath.merge(next.removed + [sel.range])
            next.frozen = next.frozen.flatMap { EditMath.subtract($0, minus: [sel.range]) }
            guard EditTimeline(duration: duration, state: next).length >= 0.2 else {
                message = "Es muss etwas übrig bleiben."
                return
            }
            selection = nil
            commit(next, keepSource: sel.range.upperBound)   // Abspielposition an die neue Naht
        } else {
            guard !selectionIsMuted else { return }
            next.muted[sel.lane] = EditMath.merge((next.muted[sel.lane] ?? []) + [sel.range])
            commit(next)
        }
    }

    /// Nur das Bild anhalten: Der Teil zeigt sein erstes Bild, der Ton läuft weiter
    func freezeSelection() {
        guard let sel = selection, sel.isVideo, !selectionIsFrozen else { return }
        var next = state
        next.frozen = (next.frozen.flatMap { EditMath.subtract($0, minus: [sel.range]) } + [sel.range])
            .sorted { $0.lowerBound < $1.lowerBound }
        commit(next)
    }

    /// Standbild wieder abspielen bzw. stillen Ton-Teil wieder hörbar machen
    func restoreSelection() {
        guard let sel = selection else { return }
        var next = state
        if sel.isVideo {
            next.frozen = next.frozen.flatMap { EditMath.subtract($0, minus: [sel.range]) }
        } else {
            next.muted[sel.lane] = (next.muted[sel.lane] ?? []).flatMap { EditMath.subtract($0, minus: [sel.range]) }
        }
        commit(next)
    }

    private func commit(_ next: EditState, keepSource: Double? = nil) {
        guard next != state else { return }
        let keep = keepSource ?? timeline.source(current)
        undoStack.append(state)
        redoStack.removeAll()
        apply(next, keepSource: keep)
    }

    /// Nur das Gezeichnete hat sich geändert (Fingertipps, Unschärfe)
    private func redraw() {
        timeline = EditTimeline(duration: duration, state: state)
        updatePointer()
        if !playing { seek(to: current) }   // angehalten zeichnet der Player erst nach einem Sprung neu
    }

    private func apply(_ next: EditState, keepSource: Double) {
        let sameCut = next.withoutDrawing == state.withoutDrawing
        state = next
        timeline = EditTimeline(duration: duration, state: next)
        if sameCut {   // nur Fingertipps oder Unschärfe: Vorschau behalten, nur neu zeichnen
            redraw()
            return
        }
        zoom = min(zoom, maxZoom)
        rebuild(keepSource: keepSource)
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        let keep = timeline.source(current)
        redoStack.append(state)
        selection = nil
        apply(last, keepSource: keep)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        let keep = timeline.source(current)
        undoStack.append(state)
        selection = nil
        apply(next, keepSource: keep)
    }

    // MARK: Exportieren

    /// Gibt es im Ergebnis hörbaren Ton?
    var hasAudio: Bool {
        sources.contains { s in s.volume > 0.001 && !timeline.audible(lane: s.id).isEmpty }
    }

    var estimatedSize: String {
        let bytes = options.estimatedBytes(natural: naturalSize, seconds: keptDuration, hasAudio: hasAudio)
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Zieldatei: nach der Aufnahme wie macOS benannt im Zielordner, sonst „… (bearbeitet)“ neben dem Original
    private func targetURL() -> URL {
        let ext = options.format.rawValue
        if let name = chosenName { return RecordingFiles.uniqueURL(targetFolder.appendingPathComponent("\(name).\(ext)")) }
        if isDraft {
            return RecordingFiles.targetURL(in: targetFolder, date: recordedAt, ext: ext)
        }
        let base = url.deletingPathExtension().lastPathComponent
        return RecordingFiles.uniqueURL(url.deletingLastPathComponent().appendingPathComponent("\(base) (bearbeitet).\(ext)"))
    }

    /// Frische Aufnahme → Zielordner der Aufnahmen, sonst neben das Original
    private var targetFolder: URL {
        isDraft ? RecordingFiles.targetFolder(DockStore.shared.config.recorder) : url.deletingLastPathComponent()
    }

    /// So hieße die Datei ohne eigenen Namen (grau im Namensfeld)
    var suggestedName: String {
        if isDraft { return RecordingFiles.baseName(date: recordedAt) }
        return "\(url.deletingPathExtension().lastPathComponent) (bearbeitet)"
    }

    /// Eingegebener Name, als Dateiname brauchbar gemacht; nil = keiner
    var chosenName: String? { RecordingFiles.safeName(fileName) }

    /// Vorlage unverändert? Dann lässt sie sich ohne Export sichern (so wie aufgenommen, ohne Mauszeiger)
    var canSaveAsRecorded: Bool { isDraft && loaded && !hasChanges }

    /// Ist das Video schon im Zielordner (Export oder „Sofort sichern“)? Ton oder Transkript allein zählen nicht.
    var videoSaved: Bool { exported.contains { ["mp4", "mov"].contains($0.pathExtension.lowercased()) } }

    /// „Sofort sichern“: Vorlage so, wie sie ist, in den Zielordner – ohne Neuberechnung. Auf demselben Laufwerk legt
    /// APFS nur einen Verweis an (keine Wartezeit, kein doppelter Platz). Das Fenster bleibt offen, z. B. für das Transkript.
    func saveAsRecorded() {
        guard canSaveAsRecorded, exportProgress == nil, !videoSaved else { return }
        let target = chosenName.map { RecordingFiles.uniqueURL(targetFolder.appendingPathComponent("\($0).\(url.pathExtension)")) }
            ?? RecordingFiles.targetURL(in: targetFolder, date: recordedAt, ext: url.pathExtension)
        do {
            try FileManager.default.copyItem(at: url, to: target)
            exported.append(target)
            message = nil
            NotificationCenter.default.post(name: .nimbleVideoSaved, object: target)
        } catch {
            message = "Sichern fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func export() {
        endFollow()   // falls das Loslassen der Maus verloren ging – sonst fehlte der Bereich im Video
        guard exportProgress == nil else { return }
        if options.format.isText {
            exportTranscript()
            return
        }
        exportTitle = "Wird exportiert …"
        if !options.format.isVideo && !hasAudio {
            message = "Kein Ton zum Exportieren – Mikrofon oder Systemton lauter stellen."
            return
        }
        player.pause()
        playing = false
        let target = targetURL()
        exportProgress = 0
        exportTask = Task {
            defer { exportTask = nil }
            do {
                let (comp, ids) = try makeComposition(includeSilent: false)
                try await RecordingExport.run(composition: comp, audioMix: audioMix(for: comp, ids: ids),
                                              videoComposition: options.format.isVideo ? videoComposition(for: comp) : nil,
                                              options: options, to: target) { [weak self] p in
                    Task { @MainActor in self?.exportProgress = p }
                }
                exportProgress = nil
                exported.append(target)
                message = nil
                if options.format.isVideo { NotificationCenter.default.post(name: .nimbleVideoSaved, object: target) }
            } catch {
                exportProgress = nil
                try? FileManager.default.removeItem(at: target)
                message = error is CancellationError ? "Export abgebrochen." : "Export fehlgeschlagen: \(error.localizedDescription)"
            }
        }
    }

    /// Transkript als Textdatei: jede Tonquelle des Ergebnisses (Schnitte gelten) einzeln abschreiben,
    /// dann nach Zeit zusammenführen – Mikrofon = „Ich“, Systemton = „Andere“.
    private func exportTranscript() {
        guard #available(macOS 26.0, *) else { return }
        guard hasAudio else {
            message = "Kein Ton zum Abschreiben – Mikrofon oder Systemton lauter stellen."
            return
        }
        player.pause()
        playing = false
        let target = transcriptURL()
        let language = transcriptLanguage
        exportTitle = "Wird transkribiert …"
        exportProgress = 0
        exportTask = Task {
            defer { exportTask = nil }
            do {
                if try await Transcript.needsDownload(language) {
                    guard Transcript.askToDownload(language) else { exportProgress = nil; return }
                    exportTitle = "Sprachmodell wird geladen …"
                    try await Transcript.download(language)
                    exportTitle = "Wird transkribiert …"
                }
                let (comp, ids) = try makeComposition(includeSilent: false)
                let used = sources.filter { ids[$0.id] != nil }
                let speakers = used.contains { $0.isMic } && used.contains { !$0.isMic }
                let length = comp.duration.seconds
                var lines: [Transcript.Line] = []
                for (k, s) in used.enumerated() {
                    guard let id = ids[s.id], let track = comp.track(withTrackID: id) else { continue }
                    let n = Double(used.count)
                    let found = try await Transcript.transcribe(track: track, of: comp, language: language, duration: length) { [weak self] p in
                        Task { @MainActor in self?.exportProgress = (Double(k) + p) / n }
                    }
                    let who: String? = speakers ? (s.isMic ? "Ich" : "Andere") : nil
                    lines += found.map { Transcript.Line(start: $0.start, speaker: who, text: $0.text) }
                }
                let text = Transcript.document(lines, recordedAt: recordedAt, length: length, speakers: speakers, language: language)
                try text.write(to: target, atomically: true, encoding: .utf8)
                exportProgress = nil
                exported.append(target)
                message = lines.isEmpty ? "Keine Sprache erkannt – stimmt die Sprache?" : nil
            } catch {
                exportProgress = nil
                try? FileManager.default.removeItem(at: target)
                message = error is CancellationError ? "Transkribieren abgebrochen." : "Transkribieren fehlgeschlagen: \(error.localizedDescription)"
            }
        }
    }

    private func transcriptURL() -> URL {
        if let name = chosenName {
            return RecordingFiles.uniqueURL(targetFolder.appendingPathComponent("\(name) Transkript.txt"))
        }
        if isDraft {
            return RecordingFiles.targetURL(in: RecordingFiles.targetFolder(DockStore.shared.config.recorder), date: recordedAt,
                                            suffix: " Transkript", ext: "txt")
        }
        let base = url.deletingPathExtension().lastPathComponent
        return RecordingFiles.uniqueURL(url.deletingLastPathComponent().appendingPathComponent("\(base) Transkript.txt"))
    }

    /// Text eines Transkripts in die Zwischenablage (auf Knopfdruck)
    func copyText(of url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message = "Transkript kopiert – in Claude oder ChatGPT einfügen."
    }

    /// Laufenden Export abbrechen – die halb geschriebene Datei wird gelöscht, die Bearbeitung bleibt
    func cancelExport() {
        exportTask?.cancel()
    }

    func close() {
        followTimer?.invalidate()
        followTimer = nil
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
    }

    /// Zeit mit Zehntelsekunde, z. B. „1:23,4“
    nonisolated static func clock(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        let s = tenths / 10
        let base = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        return "\(base),\(tenths % 10)"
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
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        title = isDraft ? "Neue Aufnahme – bearbeiten und exportieren" : "Bearbeiten – \(url.deletingPathExtension().lastPathComponent)"
        appearance = NSAppearance(named: .darkAqua)   // dunkel wie ein Schnittprogramm
        isReleasedWhenClosed = false
        delegate = self
        // Mindestgröße steht in VideoEditorView (.frame(minWidth:minHeight:)) – SwiftUI überträgt sie aufs Fenster und
        // überschreibt ein hier gesetztes `minSize` (das Fenster ließ sich sonst bis ≈ 650 pt zusammenschieben).
        contentView = NSHostingView(rootView: VideoEditorView(model: model))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self, event.window === self else { return event }
                return self.handle(event) ? nil : event
            }
        }
        Task { await model.load() }
    }

    /// Tasten: Leertaste spielt, S (oder ⌘B) schneidet, ⌫ löscht den Teil, F hält das Bild an (Standbild), ⌘Z/⇧⌘Z, ←/→ ein Bild (mit ⇧ eine Sekunde),
    /// ↑/↓ zur vorigen/nächsten Naht, Pos1/Ende, ⌘+/⌘− Zoom, ⌘E exportiert, esc hebt die Auswahl auf (beim Export: bricht ihn ab)
    private func handle(_ event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        // Beim Schreiben (Dateiname) gehören die Tasten dem Feld. Nimble hat kein Bearbeiten-Menü –
        // ⌘V, ⌘C, ⌘X, ⌘A, ⌘Z hier selbst ans Feld geben; ↩ und esc beenden das Schreiben.
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            if cmd, let action = ClipboardController.editAction(for: event.keyCode, shift: shift) {
                if !editor.tryToPerform(action, with: nil) { NSApp.sendAction(action, to: nil, from: nil) }
                return true
            }
            if cmd, event.keyCode == 14 { model.export(); return true }
            if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
                makeFirstResponder(nil)
                return true
            }
            return false
        }
        if event.keyCode == 53, model.exportProgress != nil {
            model.cancelExport()
            return true
        }
        if model.follow != nil { return true }   // Bereich folgt gerade der Maus – erst loslassen
        switch (event.keyCode, cmd) {
        case (49, false): model.togglePlay()
        case (1, false), (11, true): model.cut()
        case (51, false), (117, false):
            if let id = model.selectedCoverID { model.removeCover(id) } else { model.deleteSelection() }
        case (3, false): if model.selectionIsFrozen { model.restoreSelection() } else { model.freezeSelection() }
        case (6, true): if shift { model.redo() } else { model.undo() }
        case (14, true): model.export()
        case (123, false): model.step(shift ? -1 : -1.0 / 30)
        case (124, false): model.step(shift ? 1 : 1.0 / 30)
        case (126, false): model.jump(forward: false)
        case (125, false): model.jump(forward: true)
        case (115, _): model.seek(to: 0)
        case (119, _): model.seek(to: model.keptDuration)
        case (24, true), (69, true): model.zoom = min(model.maxZoom, model.zoom * 1.5)
        case (27, true), (78, true): model.zoom = max(1, model.zoom / 1.5)
        case (53, false):
            model.selection = nil
            model.selectedCoverID = nil
        default: return false
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.exportProgress != nil { return false }
        if model.isDraft {
            // Video schon gesichert: Vorlage wird nicht mehr gebraucht
            if model.videoSaved { return true }
            let a = NSAlert()
            a.messageText = "Video noch nicht gesichert"
            a.informativeText = (model.exported.isEmpty ? "" : "Ton oder Transkript sind gesichert, das Video noch nicht. ")
                + (model.canSaveAsRecorded
                   ? "„Sofort sichern“ legt es so ab, wie es aufgenommen wurde (ohne Mauszeiger) – ohne Wartezeit."
                   : "Ohne Export geht die Aufnahme verloren. „Video exportieren“ (⌘E) legt sie in deinen Ordner.")
            a.addButton(withTitle: "Weiter bearbeiten")
            if model.canSaveAsRecorded { a.addButton(withTitle: "Sofort sichern") }
            a.addButton(withTitle: "Verwerfen")
            let answer = a.runModal()
            if model.canSaveAsRecorded {
                if answer == .alertSecondButtonReturn {
                    model.saveAsRecorded()
                    return model.videoSaved
                }
                return answer == .alertThirdButtonReturn
            }
            return answer == .alertSecondButtonReturn
        }
        guard model.hasChanges, model.exported.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "Änderungen verwerfen?"
        a.informativeText = "Die Schnitte sind noch nicht exportiert. Das Original bleibt in jedem Fall erhalten."
        a.addButton(withTitle: "Verwerfen")
        a.addButton(withTitle: "Weiter bearbeiten")
        return a.runModal() == .alertFirstButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
        // Vorlage samt Mausweg aus dem Arbeitsordner entfernen (exportiert oder verworfen)
        if model.isDraft {
            try? FileManager.default.removeItem(at: model.url)
            try? FileManager.default.removeItem(at: PointerTrack.sidecar(for: model.url))
        }
    }


    private func cleanup() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.close()
        Self.open.removeAll { $0 === self }
    }
}

