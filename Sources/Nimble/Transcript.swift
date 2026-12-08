import AVFoundation
import Speech

/// Mitschrift einer Aufnahme: schreibt ab, was gesagt wird – mit der Spracherkennung von macOS, ganz auf dem Mac
/// (ab macOS 26). Mikrofon und Systemton liegen als getrennte Spuren vor, deshalb weiß die Mitschrift, wer spricht:
/// „Ich“ (Mikrofon) und „Andere“ (Ton vom Mac, z. B. die anderen im Call).
enum Transcript {
    struct Line: Equatable {
        var start: Double
        var speaker: String?
        var text: String
    }

    /// Sprachen zur Auswahl (Kennung für `Locale`, Name)
    static let languages: [(id: String, name: String)] = [
        ("de_DE", "Deutsch"), ("en_US", "Englisch"), ("fr_FR", "Französisch"), ("es_ES", "Spanisch"), ("it_IT", "Italienisch")
    ]

    /// Gemerkte Sprache, sonst die des Macs (falls in der Liste), sonst Deutsch
    static var savedLanguage: String {
        get {
            if let id = UserDefaults.standard.string(forKey: "transcript.language"), languages.contains(where: { $0.id == id }) { return id }
            let code = Locale.current.language.languageCode?.identifier ?? "de"
            return languages.first { $0.id.hasPrefix(code + "_") }?.id ?? "de_DE"
        }
        set { UserDefaults.standard.set(newValue, forKey: "transcript.language") }
    }

    nonisolated static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    /// Ungefähre Dauer: macOS schreibt deutlich schneller ab, als gesprochen wird (gemessen ≈ 25-fach)
    static func estimate(seconds: Double, sources: Int) -> String {
        let s = seconds * Double(max(sources, 1)) / 20
        if s < 60 { return "unter einer Minute" }
        return "ca. \(Int((s / 60).rounded(.up))) Min."
    }

    // MARK: Text

    /// Stücke nach Zeit ordnen; aufeinanderfolgende Sätze derselben Person werden ein Absatz
    /// (höchstens zwei Minuten lang, damit die Zeitmarken zum Wiederfinden reichen)
    static func paragraphs(_ lines: [Line]) -> [Line] {
        var out: [Line] = []
        for l in lines.sorted(by: { $0.start < $1.start }) {
            if var last = out.last, last.speaker == l.speaker, l.start - last.start < 120 {
                last.text += " " + l.text
                out[out.count - 1] = last
            } else {
                out.append(l)
            }
        }
        return out
    }

    static func document(_ lines: [Line], recordedAt: Date, length: Double, speakers: Bool, language: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "d. MMMM yyyy 'um' HH:mm 'Uhr'"
        var text = "Mitschrift der Aufnahme vom \(f.string(from: recordedAt)) · Länge \(stamp(length))\n"
        if speakers { text += "Ich = Mikrofon · Andere = Ton vom Mac (z. B. die anderen im Call)\n" }
        let name = languages.first { $0.id == language }?.name ?? language
        text += "Automatisch abgeschrieben (\(name)) – Namen und Fachwörter können falsch geschrieben sein.\n\n"
        let paras = paragraphs(lines)
        if paras.isEmpty { text += "(Keine Sprache erkannt.)\n" }
        for p in paras {
            text += "[\(stamp(p.start))] " + (p.speaker.map { "\($0): " } ?? "") + p.text + "\n\n"
        }
        return text
    }

    static func stamp(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Spracherkennung

    /// Muss macOS für diese Sprache erst ein Sprachmodell laden? (einmalig, von Apple)
    @available(macOS 26.0, *)
    static func needsDownload(_ language: String) async throws -> Bool {
        let locale = try await supported(language)
        let installed = await SpeechTranscriber.installedLocales
        if installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) { return false }
        let status = await AssetInventory.status(forModules: [SpeechTranscriber(locale: locale, preset: .transcription)])
        return status != .installed
    }

    @available(macOS 26.0, *)
    static func download(_ language: String) async throws {
        let locale = try await supported(language)
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
    }

    @available(macOS 26.0, *)
    static func supported(_ language: String) async throws -> Locale {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw RecorderError.message("Diese Sprache kann macOS hier nicht abschreiben.")
        }
        return locale
    }

    /// Schreibt eine Tonspur ab. Ergebnis: Startzeit (Sekunden in der Spur) und Text je erkanntem Stück.
    @available(macOS 26.0, *)
    static func transcribe(track: AVAssetTrack, of asset: AVAsset, language: String, duration: Double,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [(start: Double, text: String)] {
        let locale = try await supported(language)
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw RecorderError.message("Die Spracherkennung ist nicht bereit.")
        }
        let reader = try AVAssetReader(asset: asset)
        // Gleich im Format der Spracherkennung lesen (meist 16 kHz, einkanalig) – AVAssetReader rechnet um
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: format.settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RecorderError.message("Tonspur nicht lesbar.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecorderError.message("Tonspur nicht lesbar.") }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task { () -> [(start: Double, text: String)] in
            var found: [(start: Double, text: String)] = []
            for try await r in transcriber.results {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { found.append((r.range.start.seconds, text)) }
            }
            return found
        }
        let inputs = ReaderInputs(output: OutputBox(output), format: format, duration: duration, progress: progress)
        try await withTaskCancellationHandler {
            if let last = try await analyzer.analyzeSequence(inputs) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } onCancel: {
            reader.cancelReading()
        }
        if Task.isCancelled {
            await analyzer.cancelAndFinishNow()
            collect.cancel()
            throw CancellationError()
        }
        if reader.status == .failed { throw reader.error ?? RecorderError.message("Tonspur nicht lesbar.") }
        return try await collect.value
    }
}

/// AVAssetReader-Ausgabe für die Spracherkennung weiterreichen (wird nur nacheinander gelesen)
private final class OutputBox: @unchecked Sendable {
    let output: AVAssetReaderTrackOutput
    init(_ output: AVAssetReaderTrackOutput) { self.output = output }
}

/// Liest die Tonspur erst, wenn die Spracherkennung das nächste Stück will – so liegt nie die ganze Aufnahme im Speicher.
/// Jedes Stück trägt seine Zeit, damit stille (herausgeschnittene) Stellen die Zeitmarken nicht verschieben.
@available(macOS 26.0, *)
private struct ReaderInputs: AsyncSequence, Sendable {
    typealias Element = AnalyzerInput
    let output: OutputBox
    let format: AVAudioFormat
    let duration: Double
    let progress: @Sendable (Double) -> Void

    struct AsyncIterator: AsyncIteratorProtocol {
        let source: ReaderInputs
        mutating func next() async -> AnalyzerInput? {
            while !Task.isCancelled, let sample = source.output.output.copyNextSampleBuffer() {
                let time = sample.presentationTimeStamp
                if source.duration > 0 { source.progress(Swift.min(1, time.seconds / source.duration)) }
                guard let pcm = AudioSamples.pcm(from: sample, format: source.format) else { continue }
                return AnalyzerInput(buffer: pcm, bufferStartTime: time)
            }
            return nil
        }
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(source: self) }
}
