import AVFoundation
import AppKit
import CoreImage
import ScreenCaptureKit

/// Zeiger-Punkt und Klick-Wellen, die beim Aufnehmen ins Bild gezeichnet werden
struct RecordingOverlay: Sendable {
    var dot: CGColor?          // nil = Mauszeiger wie aufgenommen
    var clicks: CGColor?       // nil = keine Wellen
    var scale: CGFloat         // Pixel je Punkt im Video

    static func color(_ c: RecorderConfig.DotColor) -> CGColor {
        switch c {
        case .yellow: return CGColor(srgbRed: 1.00, green: 0.82, blue: 0.10, alpha: 1)
        case .red: return CGColor(srgbRed: 1.00, green: 0.25, blue: 0.25, alpha: 1)
        case .blue: return CGColor(srgbRed: 0.20, green: 0.55, blue: 1.00, alpha: 1)
        case .green: return CGColor(srgbRed: 0.25, green: 0.90, blue: 0.40, alpha: 1)
        }
    }
}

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
        var overlay: RecordingOverlay?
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
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let frameStep = CMTime(value: 1, timescale: 30)

    // nur auf `queue`
    private var started = false
    private var sessionStart = CMTime.invalid
    private var paused = false
    private var pauseBegan = CMTime.invalid
    private var offset = CMTime.zero
    private var resumeAt = CMTime.zero
    private var lastVideoTime = CMTime.invalid      // in der Zeitachse der Datei
    private var lastSourceTime = CMTime.invalid     // Rechnerzeit des zuletzt geschriebenen Bilds
    private var lastFrame: CIImage?
    private var repeatTimer: DispatchSourceTimer?

    // über `lock` von außen erreichbar
    private let lock = NSLock()
    private var _captureRect: CGRect
    private var _clicks: [(time: Double, point: CGPoint)] = []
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

    func addClick(at point: CGPoint, time: Double) {
        lock.withLock {
            _clicks.append((time, point))
            _clicks.removeAll { time - $0.time > 2 }
        }
    }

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
        config.showsCursor = options.overlay?.dot == nil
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
        if options.overlay != nil { startRepeatTimer() }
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
                repeatTimer?.cancel()
                repeatTimer = nil
                lastFrame = nil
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
        let image = CIImage(cvPixelBuffer: buffer)
        if options.overlay != nil { lastFrame = image }
        append(frame: image, buffer: buffer, at: time)
    }

    func ingest(audio sample: CMSampleBuffer, mic: Bool) {
        append(audio: sample, to: mic ? micIn : systemIn, mic: mic)
    }

    /// Für Prüfprogramme: auf der Warteschlange der Aufnahme ausführen und Wiederholung starten
    func onQueue(_ work: @escaping () -> Void) { queue.sync(execute: work) }
    func startRepeatingForTest() { if options.overlay != nil { startRepeatTimer() } }

    private static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    private func begin(at time: CMTime) {
        guard let writer, writer.startWriting() else { return }
        writer.startSession(atSourceTime: time)
        sessionStart = time
        started = true
    }

    /// Gehört ein Stück zur Aufnahme? Maßgeblich ist sein Zeitstempel, nicht wann es ankommt:
    /// Was vor der Pause entstand und erst danach eintrifft, bleibt drin – so bleiben Bild und Ton gleich lang.
    private func keeps(_ time: CMTime) -> Bool {
        guard started, time >= resumeAt else { return false }
        return !paused || time < pauseBegan
    }

    private func append(frame image: CIImage, buffer: CVPixelBuffer?, at time: CMTime) {
        guard keeps(time), let videoIn, let adaptor else { return }
        let t = time - offset
        if lastVideoTime.isValid && t <= lastVideoTime { return }
        guard videoIn.isReadyForMoreMediaData else { return }   // zu langsam: Bild auslassen statt stauen
        var out = buffer
        if let overlay = options.overlay, let pool = adaptor.pixelBufferPool {
            var target: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
            if let target {
                ci.render(compose(image, overlay: overlay, at: time.seconds), to: target)
                out = target
            }
        }
        guard let out else { return }
        if adaptor.append(out, withPresentationTime: t) {
            lastVideoTime = t
            lastSourceTime = time
        }
    }

    private func append(audio sample: CMSampleBuffer, to input: AVAssetWriterInput?, mic: Bool) {
        let peak = Self.peak(sample)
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

    /// Steht das Bild still, liefert macOS keine neuen Bilder – Punkt und Wellen sollen sich trotzdem bewegen.
    /// Dann das letzte Bild mit 30 Bildern/s weiterschreiben (nie vor die Echtzeit).
    private func startRepeatTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self, self.started, !self.paused, let frame = self.lastFrame, self.lastSourceTime.isValid,
                  self.lastSourceTime >= self.resumeAt else { return }
            let next = self.lastSourceTime + self.frameStep
            guard next.seconds < Self.now.seconds - 0.06 else { return }
            self.append(frame: frame, buffer: nil, at: next)
        }
        timer.resume()
        repeatTimer = timer
    }

    // MARK: Zeiger und Klicks einzeichnen

    private func compose(_ base: CIImage, overlay: RecordingOverlay, at time: Double) -> CIImage {
        let (rect, clicks) = lock.withLock { (_captureRect, _clicks) }
        guard rect.width > 0, rect.height > 0 else { return base }
        let sx = base.extent.width / rect.width, sy = base.extent.height / rect.height
        func pixel(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - rect.minX) * sx, y: (p.y - rect.minY) * sy) }
        var result = base
        let s = overlay.scale
        if let color = overlay.clicks {
            // Zwei Wellen kurz nacheinander, die sich ausbreiten und verblassen
            for click in clicks {
                for delay in [0.0, 0.15] {
                    let age = time - click.time - delay
                    guard age >= 0, age < 0.55 else { continue }
                    let p = age / 0.55
                    let ring = Self.ring(radius: (10 + 28 * p) * s, width: (3.5 - 1.5 * p) * s, color: color, alpha: 0.95 * (1 - p))
                    result = ring.transformed(by: .init(translationX: pixel(click.point).x - ring.extent.width / 2,
                                                        y: pixel(click.point).y - ring.extent.height / 2))
                        .composited(over: result)
                }
            }
        }
        if let color = overlay.dot {
            let mouse = pixel(NSEvent.mouseLocation)
            let dot = Self.dot(radius: 12 * s, color: color)
            result = dot.transformed(by: .init(translationX: mouse.x - dot.extent.width / 2, y: mouse.y - dot.extent.height / 2))
                .composited(over: result)
        }
        return result.cropped(to: base.extent)
    }

    private static func dot(radius: CGFloat, color: CGColor) -> CIImage {
        let halo = radius * 0.6
        return drawn(size: (radius + halo) * 2 + 4) { ctx, c in
            ctx.setFillColor(color.copy(alpha: 0.22) ?? color)     // weicher Hof, gut sichtbar auf jedem Hintergrund
            ctx.fillEllipse(in: CGRect(x: c - radius - halo, y: c - radius - halo, width: (radius + halo) * 2, height: (radius + halo) * 2))
            ctx.setFillColor(color.copy(alpha: 0.8) ?? color)
            ctx.fillEllipse(in: CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.setLineWidth(max(1.5, radius / 7))
            ctx.strokeEllipse(in: CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2))
        }
    }

    private static func ring(radius: CGFloat, width: CGFloat, color: CGColor, alpha: CGFloat) -> CIImage {
        drawn(size: radius * 2 + width * 2 + 4) { ctx, c in
            ctx.setStrokeColor(color.copy(alpha: alpha) ?? color)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2))
        }
    }

    private static func drawn(size: CGFloat, _ draw: (CGContext, CGFloat) -> Void) -> CIImage {
        let side = Int(ceil(size))
        guard side > 0, let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        ctx.setAllowsAntialiasing(true)
        draw(ctx, CGFloat(side) / 2)
        guard let image = ctx.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image)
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

    /// Lauteste Stelle eines Ton-Stücks (Float-PCM, wie ScreenCaptureKit es liefert)
    private static func peak(_ sample: CMSampleBuffer) -> Float {
        guard let format = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return 0 }
        var peak: Float = 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let n = Int(buffer.mDataByteSize) / 4
                let values = data.bindMemory(to: Float.self, capacity: n)
                var i = 0
                while i < n {
                    peak = max(peak, abs(values[i]))
                    i += 4
                }
            }
        }
        return min(peak, 1)
    }
}
