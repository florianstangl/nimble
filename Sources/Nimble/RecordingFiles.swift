import AVFoundation
import AppKit

/// Rohaufnahmen, Fertigstellen und Wiederherstellen.
///
/// Während der Aufnahme schreibt Nimble eine Roh-Datei (`.mov`, alle 2 s ein Zwischenstand) in den Arbeitsordner.
/// Bricht Nimble oder der Mac ab, bleibt sie bis zum letzten Zwischenstand lesbar. Beim Fertigstellen entsteht
/// daraus die `.mp4` im Zielordner: Bild unverändert, beide Tonquellen zu einer Spur gemischt (spielt überall),
/// die getrennten Spuren (Systemton, Mikrofon) bleiben ausgeschaltet dabei – zum Nachregeln beim Bearbeiten.
enum RecordingFiles {
    /// ~/Library/Application Support/Nimble/Aufnahmen
    static var workFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Nimble/Aufnahmen", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func newRawURL() -> URL {
        workFolder.appendingPathComponent("aufnahme-\(UUID().uuidString).mov")
    }

    /// Zielordner: eigener Ordner aus den Einstellungen, sonst der Ordner für Bildschirmfotos (Standard: Schreibtisch)
    @MainActor static func targetFolder(_ cfg: RecorderConfig) -> URL {
        if let path = cfg.folder, !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url }
        }
        return ScreenshotWatcher.screenshotFolder
    }

    /// Fertige Aufnahme, die noch auf den Export wartet (liegt im Arbeitsordner, bis exportiert oder gesichert)
    static func newMasterURL() -> URL {
        workFolder.appendingPathComponent("vorlage-\(UUID().uuidString).mp4")
    }

    /// „Bildschirmaufnahme 2026-12-01 um 09.12.33.mp4“ – wie die Bildschirmfotos von macOS; nie überschreiben
    /// Tonaufnahmen (`m4a`) heißen „Tonaufnahme …“
    static func targetURL(in folder: URL, date: Date = Date(), suffix: String = "", ext: String = "mp4") -> URL {
        uniqueURL(folder.appendingPathComponent(baseName(date: date, ext: ext) + suffix + "." + ext))
    }

    /// „Bildschirmaufnahme 2026-12-01 um 09.12.33“ (ohne Endung, ohne Prüfung auf vorhandene Dateien)
    static func baseName(date: Date, ext: String = "mp4") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        return "\(ext == "m4a" ? "Tonaufnahme" : "Bildschirmaufnahme") \(f.string(from: date))"
    }

    /// Name aus einem Eingabefeld als Dateiname: ohne „/“ und „:“, ohne Punkt vorn, ohne Endung .mp4 & Co.; leer = nil
    static func safeName(_ text: String) -> String? {
        var name = text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        for ext in ["mp4", "mov", "m4a", "wav", "txt"] where name.lowercased().hasSuffix("." + ext) {
            name = String(name.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(200))
        return name.isEmpty ? nil : name
    }

    static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).\(url.pathExtension)")
            n += 1
        }
        return candidate
    }

    /// Roh-Dateien (`.mov`) und nicht exportierte Vorlagen (`.mp4`) vom letzten Mal (Absturz, Stromausfall …)
    static func leftovers() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: workFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { ["mov", "mp4"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Begleitdateien (`.zeiger`), deren Vorlage es nicht mehr gibt
    static func removeOrphanPointerFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: workFolder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "zeiger" {
            let video = f.deletingPathExtension().appendingPathExtension("mp4")
            if !FileManager.default.fileExists(atPath: video.path) { try? FileManager.default.removeItem(at: f) }
        }
    }

    // MARK: Fertigstellen

    enum FinishError: LocalizedError {
        case unreadable, noVideo, failed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: return "Die Aufnahme ließ sich nicht lesen."
            case .noVideo: return "Die Aufnahme enthält kein Bild."
            case .failed(let s): return s
            }
        }
    }

    /// Hat die Roh-Datei ein Bild? (Sonst ist es eine Tonaufnahme → `.m4a`)
    nonisolated static func hasVideo(_ raw: URL) async -> Bool {
        let tracks = (try? await AVURLAsset(url: raw).load(.tracks)) ?? []
        return tracks.contains { $0.mediaType == .video }
    }

    /// Roh-Datei → `.mp4` (Bild wird nur umverpackt, schnell) bzw. bei Ziel `.m4a` nur Ton. Ton gemischt neu kodiert.
    nonisolated static func finish(raw: URL, to target: URL) async throws {
        let asset = AVURLAsset(url: raw)
        guard let tracks = try? await asset.load(.tracks) else { throw FinishError.unreadable }
        let audioOnly = target.pathExtension.lowercased() == "m4a"
        let video = tracks.first(where: { $0.mediaType == .video })
        guard video != nil || audioOnly else { throw FinishError.noVideo }
        let audio = tracks.filter { $0.mediaType == .audio }
        guard !(audioOnly && audio.isEmpty) else { throw FinishError.failed("Die Aufnahme enthält keinen Ton.") }
        let duration = try await asset.load(.duration)
        guard duration.seconds > 0.2 else { throw FinishError.unreadable }

        try? FileManager.default.removeItem(at: target)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: target, fileType: audioOnly ? .m4a : .mp4)
        writer.shouldOptimizeForNetworkUse = true

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []

        // Bild: unverändert übernehmen
        if let video, !audioOnly {
            let vOut = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            vOut.alwaysCopiesSampleData = false
            let vFormat = try await video.load(.formatDescriptions).first
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vFormat)
            vIn.transform = try await video.load(.preferredTransform)
            pairs.append((vOut, vIn))
        }

        if audio.count == 1 {
            let out = AVAssetReaderTrackOutput(track: audio[0], outputSettings: nil)
            let format = try await audio[0].load(.formatDescriptions).first
            pairs.append((out, AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)))
        } else if audio.count > 1 {
            // Gemischte Spur – die spielt jeder Player (Browser, Slack, Teams …)
            let mix = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            let mixIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
            pairs.append((mix, mixIn))
            // Getrennte Quellen: unverändert, aber ausgeschaltet (Player spielen nur die gemischte)
            var group = [mixIn]
            for track in audio {
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let format = try await track.load(.formatDescriptions).first
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
                input.marksOutputTrackAsEnabled = false
                pairs.append((out, input))
                group.append(input)
            }
            for (_, input) in pairs where !writer.inputs.contains(input) {
                guard writer.canAdd(input) else { throw FinishError.failed("Spur passt nicht in die Datei.") }
                writer.add(input)
            }
            let g = AVAssetWriterInputGroup(inputs: group, defaultInput: mixIn)
            if writer.canAdd(g) { writer.add(g) }
        }
        for (_, input) in pairs where !writer.inputs.contains(input) {
            guard writer.canAdd(input) else { throw FinishError.failed("Spur passt nicht in die Datei.") }
            writer.add(input)
        }
        for (output, _) in pairs {
            guard reader.canAdd(output) else { throw FinishError.failed("Spur lässt sich nicht lesen.") }
            reader.add(output)
        }

        guard reader.startReading() else { throw reader.error ?? FinishError.unreadable }
        guard writer.startWriting() else { throw writer.error ?? FinishError.failed("Datei lässt sich nicht schreiben.") }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (i, (output, input)) in pairs.enumerated() {
                group.addTask {
                    await pump(output, into: input, label: "nimble.finish.\(i)")
                }
            }
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? FinishError.unreadable
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? FinishError.failed("Die Datei wurde nicht fertig geschrieben.")
        }
    }

    /// Kopiert alle Stücke eines Ausgangs in eine Spur; `onTime` meldet die Zeit des zuletzt kopierten Stücks
    nonisolated static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String,
                                 onTime: (@Sendable (Double) -> Void)? = nil,
                                 adjust: (@Sendable (CMSampleBuffer) -> Void)? = nil) async {
        let queue = DispatchQueue(label: label)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer() {
                        adjust?(sample)
                        if !input.append(sample) { break }
                        onTime?(sample.presentationTimeStamp.seconds)
                    } else {
                        finished = true
                        input.markAsFinished()
                        done.resume()
                        return
                    }
                }
            }
        }
    }

    // MARK: Länge und Dateigröße

    nonisolated static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    nonisolated static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
}
