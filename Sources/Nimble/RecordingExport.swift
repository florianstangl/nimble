import AVFoundation

/// Wie eine Aufnahme hinausgeht: Video (MP4/MOV) in wählbarer Auflösung und Qualität, oder nur der Ton (M4A/WAV).
/// macOS kann kein MP3 erzeugen – M4A (AAC) spielt überall und ist bei gleicher Qualität kleiner.
struct ExportOptions: Equatable {
    enum Format: String, CaseIterable, Identifiable {
        case mp4, mov, m4a, wav, txt
        var id: String { rawValue }
        var isVideo: Bool { self == .mp4 || self == .mov }
        /// Transkript: nur Text, abgeschrieben von macOS (ab macOS 26)
        var isText: Bool { self == .txt }
        /// Was dieser Mac anbietet (Transkript erst ab macOS 26)
        static var available: [Format] { allCases.filter { $0 != .txt || Transcript.isAvailable } }
        var label: String {
            switch self {
            case .mp4: return "Video · MP4"
            case .mov: return "Video · MOV"
            case .m4a: return "Nur Ton · M4A"
            case .wav: return "Nur Ton · WAV"
            case .txt: return "Nur Text · Transkript"
            }
        }
        var fileType: AVFileType {
            switch self {
            case .mp4: return .mp4
            case .mov: return .mov
            case .m4a: return .m4a
            case .wav: return .wav
            case .txt: return AVFileType("public.plain-text")   // wird nie geschrieben – das Transkript ist Text
            }
        }
    }
    enum Resolution: String, CaseIterable, Identifiable {
        case original, p1080, p720
        var id: String { rawValue }
        var label: String {
            switch self {
            case .original: return "Original"
            case .p1080: return "Full HD (1080p)"
            case .p720: return "HD (720p)"
            }
        }
        /// Höchstmaß (lange × kurze Seite); nur verkleinern, nie vergrößern
        var box: CGSize? {
            switch self {
            case .original: return nil
            case .p1080: return CGSize(width: 1920, height: 1080)
            case .p720: return CGSize(width: 1280, height: 720)
            }
        }
    }
    enum Quality: String, CaseIterable, Identifiable {
        case high, medium, small
        var id: String { rawValue }
        var label: String {
            switch self {
            case .high: return "Hoch"
            case .medium: return "Mittel"
            case .small: return "Klein"
            }
        }
        /// Bits je Bildpunkt und Bild (Bildschirminhalte komprimieren gut)
        var bitsPerPixel: Double {
            switch self {
            case .high: return 0.07
            case .medium: return 0.04
            case .small: return 0.02
            }
        }
    }

    var format: Format = .mp4
    var resolution: Resolution = .original
    var quality: Quality = .medium

    static let audioBitrate = 192_000

    /// Ausgabegröße: Seitenverhältnis bleibt, gerade Zahlen
    func outputSize(for natural: CGSize) -> CGSize {
        var w = natural.width, h = natural.height
        if let box = resolution.box {
            let landscape = w >= h
            let maxW = landscape ? box.width : box.height, maxH = landscape ? box.height : box.width
            let f = min(1, maxW / max(w, 1), maxH / max(h, 1))
            w *= f
            h *= f
        }
        return CGSize(width: max(2, Int(w) / 2 * 2), height: max(2, Int(h) / 2 * 2))
    }

    func videoBitrate(for size: CGSize) -> Int {
        Int(min(max(Double(size.width * size.height) * 30 * quality.bitsPerPixel, 800_000), 25_000_000))
    }

    /// Geschätzte Dateigröße in Bytes
    func estimatedBytes(natural: CGSize, seconds: Double, hasAudio: Bool) -> Double {
        if format.isText { return seconds * 20 }   // etwa 1 kB je Minute Gespräch
        let audio: Double = hasAudio ? (format == .wav ? 48_000 * 2 * 16 : Double(Self.audioBitrate)) : 0
        let video: Double = format.isVideo ? Double(videoBitrate(for: outputSize(for: natural))) : 0
        return (audio + video) * seconds / 8
    }
}

enum RecordingExport {
    /// Schreibt eine (geschnittene) Zusammenstellung mit gemischtem Ton in die Zieldatei.
    /// `videoComposition`: zeichnet z. B. den Mauszeiger ein (gleichmäßig 30 Bilder/s)
    nonisolated static func run(composition: AVComposition, audioMix: AVAudioMix?, videoComposition: AVVideoComposition? = nil,
                                options: ExportOptions, to target: URL,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: target)
        let duration = composition.duration.seconds
        let reader = try AVAssetReader(asset: composition)
        let writer = try AVAssetWriter(outputURL: target, fileType: options.format.fileType)
        if options.format == .mp4 { writer.shouldOptimizeForNetworkUse = true }
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []
        var mixedAudio: Int?

        let videoTracks = composition.tracks(withMediaType: .video)
        if options.format.isVideo, let video = videoTracks.first {
            let natural = video.naturalSize
            let size = options.outputSize(for: natural)
            let out: AVAssetReaderOutput
            if let videoComposition {
                let o = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ])
                o.videoComposition = videoComposition
                o.alwaysCopiesSampleData = false
                out = o
            } else {
                let o = AVAssetReaderTrackOutput(track: video, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
                o.alwaysCopiesSampleData = false
                out = o
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: options.videoBitrate(for: size),
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoMaxKeyFrameIntervalDurationKey: 2,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ] as [String: Any]
            ])
            if videoComposition == nil { input.transform = video.preferredTransform }
            pairs.append((out, input))
        }

        let audioTracks = composition.tracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let mix = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            mix.audioMix = audioMix
            let settings: [String: Any] = options.format == .wav
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
                   AVLinearPCMIsBigEndianKey: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                   AVEncoderBitRateKey: ExportOptions.audioBitrate]
            pairs.append((mix, AVAssetWriterInput(mediaType: .audio, outputSettings: settings)))
            mixedAudio = pairs.count - 1
        }
        guard !pairs.isEmpty else { throw RecorderError.message(options.format.isVideo ? "Kein Bild in der Aufnahme." : "Kein Ton in der Aufnahme.") }

        for (output, input) in pairs {
            guard reader.canAdd(output), writer.canAdd(input) else { throw RecorderError.message("Dieses Format passt nicht zur Aufnahme.") }
            reader.add(output)
            writer.add(input)
        }
        try Task.checkCancellation()
        guard reader.startReading() else { throw reader.error ?? RecorderError.message("Aufnahme nicht lesbar.") }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.message("Datei lässt sich nicht schreiben.") }
        writer.startSession(atSourceTime: .zero)
        // Abbrechen: Lesen beenden – dann liefert jede Spur nichts mehr, die Pumpen laufen aus
        let cancel = { reader.cancelReading() }

        // Fortschritt an der ersten Spur (Bild, sonst Ton) ablesen
        let report: @Sendable (Double) -> Void = { t in
            if duration > 0 { progress(min(1, t / duration)) }
        }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (i, (output, input)) in pairs.enumerated() {
                    let onTime: (@Sendable (Double) -> Void)? = i == 0 ? report : nil
                    // Gemischter Ton: sanft begrenzen – reden beide gleichzeitig (oder ist verstärkt), knackst nichts
                    let adjust: (@Sendable (CMSampleBuffer) -> Void)? = i == mixedAudio ? AudioGain.limitMixed : nil
                    group.addTask {
                        await RecordingFiles.pump(output, into: input, label: "nimble.export.\(i)", onTime: onTime, adjust: adjust)
                    }
                }
            }
        } onCancel: {
            cancel()
        }
        if Task.isCancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: target)
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? RecorderError.message("Lesen fehlgeschlagen.")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecorderError.message("Die Datei wurde nicht fertig.") }
        progress(1)
    }
}
