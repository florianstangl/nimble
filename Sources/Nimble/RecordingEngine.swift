import AVFoundation
import CoreImage
import AppKit
import ScreenCaptureKit

/// Nimmt über ScreenCaptureKit auf und schreibt eine Roh-Datei: Bild (H.264), Systemton und Mikrofon als
/// getrennte Spuren. Alle 2 s ein Zwischenstand – bricht etwas ab, bleibt die Datei bis dahin lesbar.
/// Pausen werden aus der Zeitachse herausgerechnet. Alles läuft auf einer eigenen Warteschlange.
@available(macOS 15.0, *)
final class RecordingEngine: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate,
                             AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Options {
        var width: Int
        var height: Int
        var systemAudio: Bool
        var microphone: Bool
        var microphoneID: String?
        /// Ohne Mauszeiger aufnehmen – den zeichnet erst der Export ein (siehe `PointerTrack`)
        var hidesCursor = false
        /// Nur Ton: keine Bildspur, die Datei beginnt mit dem ersten Ton-Stück
        var audioOnly = false
        /// iPhone per Kabel statt ScreenCaptureKit: Bild + Ton des iPhones, Mikrofon über dieselbe Sitzung.
        /// Die Bildgröße steht erst mit dem ersten Bild fest (`width`/`height` werden dann nicht gebraucht).
        var phone: PhoneSource? = nil
        /// Bildspur in der Größe des ersten Bilds, spätere Bilder anderer Größe eingepasst (iPhone; Prüfprogramme)
        var sizeFromFirstFrame = false
        var framesFromFirst: Bool { sizeFromFirstFrame || phone != nil }
    }

    let raw: URL
    /// Wird auf der Haupt-Warteschlange gemeldet, wenn macOS die Aufnahme beendet (Ruhezustand, Bildschirm weg …)
    var onStop: (@MainActor (Error?) -> Void)?

    private let options: Options
    private let filter: SCContentFilter?     // nil nur in Prüfprogrammen (ohne Bildschirm-Freigabe)
    private let queue = DispatchQueue(label: "de.florian.nimble.recorder", qos: .userInitiated)
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var systemIn: AVAssetWriterInput?
    private var micIn: AVAssetWriterInput?
    private let frameStep = CMTime(value: 1, timescale: 30)

    // nur auf `queue`
    private var started = false
    private var sessionStart = CMTime.invalid
    private var paused = false
    private var pauseBegan = CMTime.invalid
    private var offset = CMTime.zero
    private var resumeAt = CMTime.zero
    private var lastVideoTime = CMTime.invalid      // in der Zeitachse der Datei
    /// Ende des zuletzt geschriebenen Ton-Stücks je Quelle (true = Mikrofon), Zeitachse der Datei
    private var audioEnd: [Bool: CMTime] = [:]
    /// Format des ersten Mikrofon-Stücks – nach einem Mikrofonwechsel wird darauf umgerechnet
    private var micFormat: AVAudioFormat?
    private var micConverter: AVAudioConverter?
    private var streamConfig: SCStreamConfiguration?
    // iPhone-Quelle
    private var phoneVideo: AVCaptureVideoDataOutput?
    private var phoneAudio: AVCaptureAudioDataOutput?
    private var micOutput: AVCaptureAudioDataOutput?
    private var micInput: AVCaptureDeviceInput?
    private var phoneObservers: [NSObjectProtocol] = []
    /// Größe der Bildspur; Bilder in anderer Größe (iPhone gedreht) werden eingepasst
    private var canvas = (width: 0, height: 0)
    private lazy var imageContext = CIContext(options: [.cacheIntermediates: false])

    // über `lock` von außen erreichbar
    private let lock = NSLock()
    private var _captureRect: CGRect
    private var _sessionStart: Double?
    private var _levels: (system: Float, mic: Float) = (0, 0)
    private var _muted: (system: Bool, mic: Bool) = (false, false)

    init(filter: SCContentFilter?, options: Options, captureRect: CGRect, raw: URL) {
        self.filter = filter
        self.options = options
        self._captureRect = captureRect
        self.raw = raw
        super.init()
    }

    /// Aufgenommener Bereich in Bildschirmkoordinaten (unten links) – für Zeiger und Klicks; folgt einem Fenster
    var captureRect: CGRect {
        get { lock.withLock { _captureRect } }
        set { lock.withLock { _captureRect = newValue } }
    }

    /// Lautstärke-Spitzen 0…1 seit der letzten Abfrage
    func takeLevels() -> (system: Float, mic: Float) {
        lock.withLock {
            let l = _levels
            _levels = (0, 0)
            return l
        }
    }

    /// Quelle stumm schalten: Es wird weiter geschrieben, aber Stille – so bleiben Bild und Ton gleich lang,
    /// und vom stummen Teil landet nichts in der Datei
    func setMuted(_ muted: Bool, mic: Bool) {
        lock.withLock { if mic { _muted.mic = muted } else { _muted.system = muted } }
    }

    func isMuted(mic: Bool) -> Bool { lock.withLock { mic ? _muted.mic : _muted.system } }

    /// Anderes Mikrofon während der Aufnahme (nil = Standard von macOS)
    func switchMicrophone(to id: String?) async throws {
        if let phone = options.phone {
            guard options.microphone else { throw RecorderError.message("Die Aufnahme läuft ohne Mikrofon.") }
            try phone.configure { s in
                let old = micInput
                if let old { s.removeInput(old) }
                do {
                    try addMicrophone(id: id, to: s)
                } catch {
                    if let old, s.canAddInput(old) { try? reconnect(old, in: s) }
                    throw error
                }
            }
            return
        }
        guard let stream, let streamConfig, options.microphone else { throw RecorderError.message("Die Aufnahme läuft ohne Mikrofon.") }
        streamConfig.microphoneCaptureDeviceID = id ?? AVCaptureDevice.default(for: .audio)?.uniqueID
        try await stream.updateConfiguration(streamConfig)
    }

    /// Rechnerzeit (Sekunden) des ersten Bilds = Zeit 0 der Datei; nil, solange noch kein Bild kam
    var sessionStartSeconds: Double? { lock.withLock { _sessionStart } }

    // MARK: Start/Stopp

    func start() async throws {
        try prepareWriter()
        if let phone = options.phone {
            try startPhoneCapture(phone)
        } else {
            try await startCapture()
        }
    }

    /// Roh-Datei mit Bild- und Tonspuren anlegen (noch ohne Aufnahme)
    func prepareWriter() throws {
        try FileManager.default.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: raw, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        defer { self.writer = writer }
        func audioInput(channels: Int, bitrate: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            return input
        }
        if options.audioOnly || options.framesFromFirst {
            // iPhone: Bildspur erst mit dem ersten Bild (`addVideoInput`) – vorher ist die Größe unbekannt
            if options.systemAudio { systemIn = audioInput(channels: 2, bitrate: 160_000) }
            if options.microphone { micIn = audioInput(channels: 1, bitrate: 96_000) }
            return
        }
        addVideoInput(width: options.width, height: options.height, to: writer)
        if options.systemAudio { systemIn = audioInput(channels: 2, bitrate: 160_000) }
        if options.microphone { micIn = audioInput(channels: 1, bitrate: 96_000) }
    }

    /// Bildspur anlegen (nur vor `startWriting`)
    private func addVideoInput(width: Int, height: Int, to writer: AVAssetWriter) {
        canvas = (width, height)
        let pixels = Double(width * height)
        // Hohe Qualität als Vorlage – Größe und Format entscheidet erst der Export
        let bitrate = min(max(pixels * 30 * 0.06, 4_000_000), 16_000_000)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrate),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ] as [String: Any]
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        self.videoIn = video
    }

    // MARK: iPhone

    /// Bild, Ton des iPhones und Mikrofon an die schon laufende Vorschau-Sitzung hängen
    private func startPhoneCapture(_ phone: PhoneSource) throws {
        try phone.configure { s in
            do {
                let video = AVCaptureVideoDataOutput()
                video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                video.alwaysDiscardsLateVideoFrames = true
                phoneVideo = video
                video.setSampleBufferDelegate(self, queue: queue)
                try connect(video, port: phone.port(.video), in: s, missing: "Das iPhone liefert kein Bild.")
                if options.systemAudio, let port = phone.port(.audio) {
                    let audio = AVCaptureAudioDataOutput()
                    audio.audioSettings = Self.pcmSettings(channels: 2)
                    phoneAudio = audio
                    audio.setSampleBufferDelegate(self, queue: queue)
                    try connect(audio, port: port, in: s, missing: "Der Ton des iPhones lässt sich nicht aufnehmen.")
                }
                if options.microphone { try addMicrophone(id: options.microphoneID, to: s) }
            } catch {
                removeOutputs(from: s)
                throw error
            }
        }
        phone.start()
        // iPhone abgezogen oder Sitzung gestört → wie bei ScreenCaptureKit melden
        let stopped: @Sendable (Notification) -> Void = { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onStop?(error ?? RecorderError.message("Das iPhone wurde getrennt.")) }
            }
        }
        phoneObservers = [
            NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: phone.device,
                                                   queue: nil, using: stopped),
            NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: phone.session,
                                                   queue: nil, using: stopped)
        ]
    }

    private static func pcmSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
         AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
         AVLinearPCMIsNonInterleaved: false]
    }

    private func connect(_ output: AVCaptureOutput, port: AVCaptureInput.Port?, in s: AVCaptureSession, missing: String) throws {
        guard let port, s.canAddOutput(output) else { throw RecorderError.message(missing) }
        s.addOutputWithNoConnections(output)
        let c = AVCaptureConnection(inputPorts: [port], output: output)
        guard s.canAddConnection(c) else { throw RecorderError.message(missing) }
        s.addConnection(c)
    }

    /// Mikrofon in die iPhone-Sitzung (innerhalb von begin/commitConfiguration aufrufen)
    private func addMicrophone(id: String?, to s: AVCaptureSession) throws {
        guard let device = id.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .audio) else {
            throw RecorderError.message("Kein Mikrofon gefunden.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard s.canAddInput(input) else { throw RecorderError.message("Das Mikrofon ist belegt.") }
        s.addInputWithNoConnections(input)
        do {
            try reconnect(input, in: s)
        } catch {
            s.removeInput(input)
            throw error
        }
        micInput = input
    }

    private func reconnect(_ input: AVCaptureDeviceInput, in s: AVCaptureSession) throws {
        if !s.inputs.contains(input) { s.addInputWithNoConnections(input) }
        let output: AVCaptureAudioDataOutput
        if let micOutput {
            output = micOutput
        } else {
            output = AVCaptureAudioDataOutput()
            output.audioSettings = Self.pcmSettings(channels: 1)
            micOutput = output
            output.setSampleBufferDelegate(self, queue: queue)
            guard s.canAddOutput(output) else { throw RecorderError.message("Das Mikrofon lässt sich nicht aufnehmen.") }
            s.addOutputWithNoConnections(output)
        }
        let port = input.ports.first { $0.mediaType == .audio }
        guard let port else { throw RecorderError.message("Das Mikrofon liefert keinen Ton.") }
        let c = AVCaptureConnection(inputPorts: [port], output: output)
        guard s.canAddConnection(c) else { throw RecorderError.message("Das Mikrofon lässt sich nicht aufnehmen.") }
        s.addConnection(c)
        micInput = input
    }

    /// Eigene Ausgänge wieder aus der Sitzung nehmen – Vorschau und Ton am Mac laufen weiter
    private func detachPhone() {
        phoneObservers.forEach(NotificationCenter.default.removeObserver)
        phoneObservers = []
        options.phone?.configure(removeOutputs)
    }

    /// Innerhalb von `PhoneSource.configure` aufrufen
    private func removeOutputs(from s: AVCaptureSession) {
        for output in [phoneVideo, phoneAudio, micOutput] as [AVCaptureOutput?] {
            if let output, s.outputs.contains(output) { s.removeOutput(output) }
        }
        if let micInput, s.inputs.contains(micInput) { s.removeInput(micInput) }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate / AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sample.isValid, let phone = options.phone else { return }
        let pts = sample.presentationTimeStamp
        let time = phone.hostTime(pts)
        if output === phoneVideo {
            guard let buffer = sample.imageBuffer else { return }
            ingest(video: buffer, at: time)
            return
        }
        let mic = output === micOutput
        guard mic || output === phoneAudio else { return }
        guard let piece = time == pts ? sample : Self.shift(sample, by: pts - time) else { return }
        ingest(audio: piece, mic: mic)
    }

    private func startCapture() async throws {
        guard let filter else { throw RecorderError.message("Kein Aufnahmebereich.") }
        let config = SCStreamConfiguration()
        config.width = options.width
        config.height = options.height
        // Nur Ton: ScreenCaptureKit braucht trotzdem einen Bildschirm – winzig und selten, die Bilder werden verworfen
        config.minimumFrameInterval = options.audioOnly ? CMTime(value: 1, timescale: 1) : frameStep
        if options.audioOnly {
            config.width = 64
            config.height = 36
        }
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 8
        config.showsCursor = !options.hidesCursor
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = options.microphone
        if let id = options.microphoneID { config.microphoneCaptureDeviceID = id }
        if let rect = sourceRect { config.sourceRect = rect }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if options.microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        self.stream = stream
        streamConfig = config
        try await stream.startCapture()
    }

    /// Bereich innerhalb des Bildschirms (Punkte, oben links), wenn nur ein Teil aufgenommen wird
    var sourceRect: CGRect?

    func pause() {
        queue.async { [self] in
            guard !paused else { return }
            paused = true
            pauseBegan = Self.now
        }
    }

    func resume() {
        queue.async { [self] in
            guard paused else { return }
            let now = Self.now
            if pauseBegan.isValid { offset = offset + (now - pauseBegan) }
            resumeAt = now
            paused = false
        }
    }

    /// Fehler des Schreibens (für Hinweise und Prüfprogramme)
    var writerError: Error? { writer?.error }

    /// Beendet die Aufnahme. true = Roh-Datei hat Inhalt.
    func stop() async -> Bool {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        if options.phone != nil { detachPhone() }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in
                guard started, let writer, writer.status == .writing else {
                    writer?.cancelWriting()
                    done.resume(returning: false)
                    return
                }
                videoIn?.markAsFinished()
                systemIn?.markAsFinished()
                micIn?.markAsFinished()
                writer.finishWriting {
                    done.resume(returning: writer.status == .completed)
                }
            }
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onStop?(error) }
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid else { return }
        switch type {
        case .screen:
            guard !options.audioOnly else { return }
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete,
                  let buffer = sample.imageBuffer else { return }
            ingest(video: buffer, at: sample.presentationTimeStamp)
        case .audio:
            ingest(audio: sample, mic: false)
        case .microphone:
            ingest(audio: sample, mic: true)
        @unknown default:
            break
        }
    }

    // MARK: Schreiben (nur auf `queue`)

    func ingest(video buffer: CVPixelBuffer, at time: CMTime) {
        if !started {
            if videoIn == nil, options.framesFromFirst, let writer {
                let size = Self.phoneCanvas(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
                addVideoInput(width: size.width, height: size.height, to: writer)
            }
            begin(at: time)
        }
        guard let frame = options.framesFromFirst ? fitted(buffer) : buffer else { return }
        append(frame: frame, at: time)
    }

    /// Bildspur für das iPhone: Größe des ersten Bilds, gerade Zahlen, längste Seite höchstens 4096
    static func phoneCanvas(width: Int, height: Int) -> (width: Int, height: Int) {
        let shrink = min(1, 4096 / Double(max(width, height, 1)))
        return (max(2, Int(Double(width) * shrink) / 2 * 2), max(2, Int(Double(height) * shrink) / 2 * 2))
    }

    /// Bild in die Größe der Bildspur einpassen (gedrehtes iPhone: mit schwarzen Rändern, nie verzerrt)
    private func fitted(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w != canvas.width || h != canvas.height else { return buffer }
        guard let pool = adaptor?.pixelBufferPool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
        let target = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        let scale = min(target.width / CGFloat(w), target.height / CGFloat(h))
        let dx = (target.width - CGFloat(w) * scale) / 2, dy = (target.height - CGFloat(h) * scale) / 2
        let image = CIImage(cvPixelBuffer: buffer)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: dx, y: dy)))
            .composited(over: CIImage(color: .black).cropped(to: target))
        imageContext.render(image, to: out, bounds: target, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }

    func ingest(audio sample: CMSampleBuffer, mic: Bool) {
        if options.audioOnly, !started, sample.isValid { begin(at: sample.presentationTimeStamp) }
        append(audio: sample, to: mic ? micIn : systemIn, mic: mic)
    }

    /// Für Prüfprogramme: auf der Warteschlange der Aufnahme ausführen
    func onQueue(_ work: @escaping () -> Void) { queue.sync(execute: work) }

    private static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    private func begin(at time: CMTime) {
        guard let writer, writer.startWriting() else { return }
        writer.startSession(atSourceTime: time)
        sessionStart = time
        lock.withLock { _sessionStart = time.seconds }
        started = true
    }

    /// Gehört ein Stück zur Aufnahme? Maßgeblich ist sein Zeitstempel, nicht wann es ankommt:
    /// Was vor der Pause entstand und erst danach eintrifft, bleibt drin – so bleiben Bild und Ton gleich lang.
    private func keeps(_ time: CMTime) -> Bool {
        guard started, time >= resumeAt else { return false }
        return !paused || time < pauseBegan
    }

    private func append(frame buffer: CVPixelBuffer, at time: CMTime) {
        guard keeps(time), let videoIn, let adaptor else { return }
        let t = time - offset
        if lastVideoTime.isValid && t <= lastVideoTime { return }
        guard videoIn.isReadyForMoreMediaData else { return }   // zu langsam: Bild auslassen statt stauen
        if adaptor.append(buffer, withPresentationTime: t) { lastVideoTime = t }
    }

    private func append(audio sample: CMSampleBuffer, to input: AVAssetWriterInput?, mic: Bool) {
        let muted = isMuted(mic: mic)
        let peak = muted ? 0 : AudioPeak.of(sample)
        lock.withLock {
            if mic { _levels.mic = max(_levels.mic, peak) } else { _levels.system = max(_levels.system, peak) }
        }
        let time = sample.presentationTimeStamp
        guard keeps(time), time >= sessionStart, let input, input.isReadyForMoreMediaData else { return }
        var piece: CMSampleBuffer? = mic ? normalizedMic(sample) : sample
        // Stumm: echtes Stück durch Stille gleicher Länge ersetzen. Geht das nicht, lieber gar nichts schreiben
        // (die Lücke füllt das nächste Stück mit Stille) – nie den echten Ton.
        if muted, let p = piece, let desc = p.formatDescription {
            piece = AudioSamples.silence(format: desc, frames: CMSampleBufferGetNumSamples(p), at: p.presentationTimeStamp)
        } else if muted {
            piece = nil
        }
        guard let piece else { return }
        var t = time - offset
        if let end = audioEnd[mic] {
            if t - end > Self.gapLimit {
                // Lücke (z. B. beim Mikrofonwechsel) mit Stille füllen – AAC hängt Stücke sonst aneinander,
                // und der Ton liefe dem Bild davon
                fillSilence(from: end, to: t, like: piece, into: input)
            } else if piece !== sample, t < end {
                t = end      // umgerechnete Stücke dürfen sich nicht überlappen
            }
        }
        let out = piece.presentationTimeStamp == t ? piece : Self.shift(piece, by: piece.presentationTimeStamp - t)
        guard let out, input.isReadyForMoreMediaData, input.append(out) else { return }
        audioEnd[mic] = t + Self.duration(of: out)
    }

    /// Ab dieser Lücke zwischen zwei Ton-Stücken wird Stille eingefügt
    static let gapLimit = CMTime(value: 1, timescale: 10)

    private func fillSilence(from start: CMTime, to end: CMTime, like piece: CMSampleBuffer, into input: AVAssetWriterInput) {
        guard let desc = piece.formatDescription,
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee.mSampleRate, rate > 0,
              (end - start).seconds < 30 else { return }   // so große Lücken gibt es nicht – lieber nichts erfinden
        var frames = Int(((end - start).seconds * rate).rounded())
        var at = start
        while frames > 0 {
            let n = min(frames, Int(rate) / 10)
            guard input.isReadyForMoreMediaData, let quiet = AudioSamples.silence(format: desc, frames: n, at: at),
                  input.append(quiet) else { return }
            at = at + CMTime(value: CMTimeValue(n), timescale: CMTimeScale(rate))
            frames -= n
        }
    }

    private static func duration(of sample: CMSampleBuffer) -> CMTime {
        let d = CMSampleBufferGetDuration(sample)
        if d.isValid, d > .zero { return d }
        guard let desc = sample.formatDescription,
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee.mSampleRate, rate > 0 else { return .zero }
        return CMTime(value: CMTimeValue(CMSampleBufferGetNumSamples(sample)), timescale: CMTimeScale(rate))
    }

    /// Mikrofon-Stück im Format des ersten Stücks: Ein anderes Mikrofon kann ein anderes Format liefern,
    /// die Tonspur der Datei bleibt aber bei einem. nil = ließ sich nicht umrechnen (die Lücke wird Stille).
    private func normalizedMic(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let desc = sample.formatDescription,
              CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee.mFormatID == kAudioFormatLinearPCM else { return sample }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        guard let target = micFormat else { micFormat = format; return sample }
        if format == target { micConverter = nil; return sample }
        if micConverter?.inputFormat != format { micConverter = AVAudioConverter(from: format, to: target) }
        guard let converter = micConverter, let input = AudioSamples.pcm(from: sample, format: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / format.sampleRate) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.frameLength > 0 else { return nil }
        return AudioSamples.sample(from: output, at: sample.presentationTimeStamp)
    }

    // MARK: Ton-Hilfen

    private static func shift(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(count, 1))
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - offset
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - offset }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }
}

/// Ton-Stücke bauen: Stille im selben Format, PCM-Puffer hin und zurück
enum AudioSamples {
    /// Stille (Nullen) im Format `desc` – geht für alle unkomprimierten Formate, auch Ganzzahl und verschachtelt
    static func silence(format desc: CMFormatDescription, frames: Int, at time: CMTime) -> CMSampleBuffer? {
        guard frames > 0, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBytesPerFrame > 0 else { return nil }
        let planes = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(asbd.mChannelsPerFrame) : 1
        let bytes = Int(asbd.mBytesPerFrame) * frames * planes
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr
        else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: desc,
                                                                    sampleCount: frames, presentationTimeStamp: time,
                                                                    packetDescriptions: nil, sampleBufferOut: &out) == noErr
        else { return nil }
        return out
    }

    static func pcm(from sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                           into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }

    static func sample(from buffer: AVAudioPCMBuffer, at time: CMTime) -> CMSampleBuffer? {
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false,
                                                              makeDataReadyCallback: nil, refcon: nil,
                                                              formatDescription: buffer.format.formatDescription,
                                                              sampleCount: CMItemCount(buffer.frameLength),
                                                              presentationTimeStamp: time, packetDescriptions: nil,
                                                              sampleBufferOut: &out) == noErr,
              let out,
              CMSampleBufferSetDataBufferFromAudioBufferList(out, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                             flags: 0, bufferList: buffer.audioBufferList) == noErr
        else { return nil }
        return out
    }
}
