import AVFoundation
import AppKit
import ScreenCaptureKit

/// Nimmt über ScreenCaptureKit auf und schreibt eine Roh-Datei: Bild (H.264), Systemton und Mikrofon als
/// getrennte Spuren. Alle 2 s ein Zwischenstand – bricht etwas ab, bleibt die Datei bis dahin lesbar.
/// Pausen werden aus der Zeitachse herausgerechnet. Alles läuft auf einer eigenen Warteschlange.
@available(macOS 15.0, *)
final class RecordingEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Options {
        var width: Int
        var height: Int
        var systemAudio: Bool
        var microphone: Bool
        var microphoneID: String?
        /// Ohne Mauszeiger aufnehmen – den zeichnet erst der Export ein (siehe `PointerTrack`)
        var hidesCursor = false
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

    // über `lock` von außen erreichbar
    private let lock = NSLock()
    private var _captureRect: CGRect
    private var _sessionStart: Double?
    private var _levels: (system: Float, mic: Float) = (0, 0)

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

    /// Rechnerzeit (Sekunden) des ersten Bilds = Zeit 0 der Datei; nil, solange noch kein Bild kam
    var sessionStartSeconds: Double? { lock.withLock { _sessionStart } }

    // MARK: Start/Stopp

    func start() async throws {
        try prepareWriter()
        try await startCapture()
    }

    /// Roh-Datei mit Bild- und Tonspuren anlegen (noch ohne Aufnahme)
    func prepareWriter() throws {
        try FileManager.default.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: raw, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let pixels = Double(options.width * options.height)
        // Hohe Qualität als Vorlage – Größe und Format entscheidet erst der Export
        let bitrate = min(max(pixels * 30 * 0.06, 4_000_000), 16_000_000)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: options.width,
            AVVideoHeightKey: options.height,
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
            kCVPixelBufferWidthKey as String: options.width,
            kCVPixelBufferHeightKey as String: options.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        func audioInput(channels: Int, bitrate: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            return input
        }
        if options.systemAudio { systemIn = audioInput(channels: 2, bitrate: 160_000) }
        if options.microphone { micIn = audioInput(channels: 1, bitrate: 96_000) }
        self.writer = writer
        self.videoIn = video
    }

    private func startCapture() async throws {
        guard let filter else { throw RecorderError.message("Kein Aufnahmebereich.") }
        let config = SCStreamConfiguration()
        config.width = options.width
        config.height = options.height
        config.minimumFrameInterval = frameStep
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
        if !started { begin(at: time) }
        append(frame: buffer, at: time)
    }

    func ingest(audio sample: CMSampleBuffer, mic: Bool) {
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
        let peak = AudioPeak.of(sample)
        lock.withLock {
            if mic { _levels.mic = max(_levels.mic, peak) } else { _levels.system = max(_levels.system, peak) }
        }
        let time = sample.presentationTimeStamp
        guard keeps(time), time >= sessionStart, let input, input.isReadyForMoreMediaData else { return }
        if offset == .zero {
            input.append(sample)
        } else if let shifted = Self.shift(sample, by: offset) {
            input.append(shifted)
        }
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
