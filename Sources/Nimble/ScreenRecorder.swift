import AppKit
import AVFoundation
import IOKit.pwr_mgt
import ScreenCaptureKit

/// Modul Bildschirmaufnahme: Auswahl → Countdown → Aufnahme mit leuchtendem Rahmen und Steuerleiste →
/// Sichern als `.mp4` (gemischter Ton + getrennte Spuren). Ab macOS 15.
@MainActor
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    enum State { case idle, selecting, countdown, recording, finishing }
    private(set) var state = State.idle

    nonisolated static var isSupported: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    private var store: DockStore { DockStore.shared }
    private var cfg: RecorderConfig { store.config.recorder }
    private var hotKeySignature = ""
    private var recoveredOnce = false

    private var selection: RecordSelection?
    private var engineBox: AnyObject?
    private var frame: RecordingFrame?
    private var pill: RecordingPill?
    private var statusItem: NSStatusItem?
    private var ticker: Timer?
    private var windowTracker: Timer?
    private var levelTimer: Timer?
    /// Mausweg (nur mit Bearbeitungsfenster – dann wird ohne Zeiger aufgenommen)
    private var pointer: PointerRecorder?
    private var awake: IOPMAssertionID = 0
    private var choice: RecordChoice?
    /// iPhone-Vorschau während der Aufnahme (aus der Auswahl übernommen)
    private var phone: PhonePreview?
    private var startedAt = Date()
    private var pausedTotal: TimeInterval = 0
    private var pausedSince: Date?
    private var lastDiskCheck = Date()
    /// Laufzeit, bei der nach der Höchstdauer gefragt wird; „Weiter aufnehmen“ schiebt sie hinaus
    private var limitAt: TimeInterval = 0
    /// Seit wann die Frage nach der Höchstdauer steht
    private var limitAskedAt: Date?
    private var stopReason: String?
    private var micName = ""
    /// Mikrofon angesteckt/abgezogen während der Aufnahme → Liste in der Leiste auffrischen
    private var deviceObservers: [NSObjectProtocol] = []

    // MARK: Ein/aus, Kürzel

    func sync() {
        let on = store.config.modules.recorder && Self.isSupported
        let combo = on ? cfg.hotKey : nil
        let sig = combo.map(\.signature) ?? "none"
        if sig != hotKeySignature {
            hotKeySignature = sig
            if let combo {
                HotKeyManager.shared.set(group: "recorder", bindings: [
                    .init(combo: combo) { [weak self] in self?.toggle() }
                ])
            } else {
                HotKeyManager.shared.clear(group: "recorder")
            }
        }
        if on && !recoveredOnce {
            recoveredOnce = true
            recoverLeftovers()
        }
    }

    /// Kürzel/Menü: Auswahl öffnen, oder laufende Aufnahme beenden
    func toggle() {
        switch state {
        case .idle: begin()
        case .selecting: selection?.cancel()
        case .countdown: cancelCountdown()
        case .recording: stop()
        case .finishing: break
        }
    }

    var isRecording: Bool { state == .recording }
    var isPaused: Bool { pausedSince != nil }

    // MARK: Auswahl

    private func begin() {
        guard Self.isSupported else {
            alert("Bildschirmaufnahme braucht macOS 15 oder neuer.", info: "Auf diesem Mac lässt sich nur ein Bildschirmfoto aufnehmen.")
            return
        }
        // Das iPhone braucht keine Bildschirm-Freigabe – nur die Kamera (fragt die Auswahl)
        guard cfg.mode == .iphone || CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            alert("Nimble braucht die Freigabe „Bildschirm- & Systemaudioaufnahme“.",
                  info: "Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme → Nimble einschalten. Danach Nimble neu starten.",
                  openSettings: true)
            return
        }
        state = .selecting
        pill?.close()
        let sel = RecordSelection(store: store) { [weak self] choice in
            guard let self else { return }
            self.selection = nil
            if let choice { self.prepare(choice) } else { self.state = .idle }
        }
        selection = sel
        sel.show()
    }

    // MARK: Countdown und Start

    private var countdownTask: Task<Void, Never>?

    private func prepare(_ choice: RecordChoice) {
        self.choice = choice
        phone = choice.phone
        let pill = RecordingPill()
        pill.model.onPause = { [weak self] in self?.togglePause() }
        pill.model.onStop = { [weak self] in self?.stop() }
        pill.model.onMute = { [weak self] mic in self?.toggleMute(mic: mic) }
        pill.model.onContinue = { [weak self] in self?.continuePastLimit() }
        pill.model.onPickMic = { [weak self] choice in self?.switchMicrophone(to: choice) }
        pill.model.onEdit = { [weak self] url in
            self?.pill?.close()
            VideoEditorWindow.open(url)
        }
        pill.model.onClose = { [weak self] in self?.pill?.close() }
        pill.model.onTranscript = { [weak self] url, language in self?.transcribe(url, language: language) }
        self.pill = pill
        // Nur Ton / iPhone: kein Rahmen – es gibt keinen Bereich auf dem Mac
        if choice.mode.picksOnScreen {
            frame = RecordingFrame(rect: choice.rect, color: RecorderColors.frame(cfg.frameColor), inside: choice.mode == .screen)
        }
        // Steuerleiste und rotes Symbol schon jetzt zeigen: Sie müssen beim Start sichtbar sein,
        // damit die Aufnahme genau diese Fenster auslassen kann (Docks & Co. bleiben im Video)
        pill.set(cfg.countdown ? .countdown(3) : .starting)
        pill.place(near: choice.rect)
        showStatusItem()

        state = .countdown
        countdownTask = Task { [weak self] in
            guard let self else { return }
            // Mikrofon-Freigabe vorher klären (fragt macOS beim ersten Mal)
            var micAllowed = self.cfg.microphone
            if micAllowed {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: break
                case .notDetermined: micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
                default: micAllowed = false
                }
                if !micAllowed {
                    pill.model.note = "Mikrofon nicht freigegeben – Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon → Nimble."
                }
            }
            if self.cfg.countdown {
                for n in stride(from: 3, through: 1, by: -1) {
                    pill.set(.countdown(n))
                    pill.place(near: choice.rect)
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    if Task.isCancelled { return }
                }
            }
            guard self.state == .countdown else { return }
            if #available(macOS 15.0, *) {
                await self.start(choice, microphone: micAllowed)
            }
        }
    }

    private func closePhone() {
        phone?.close()
        phone = nil
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        closePhone()
        frame?.close()
        frame = nil
        pill?.close()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
        state = .idle
    }

    @available(macOS 15.0, *)
    private var engine: RecordingEngine? { engineBox as? RecordingEngine }

    @available(macOS 15.0, *)
    private func start(_ choice: RecordChoice, microphone: Bool) async {
        do {
            if choice.mode == .iphone {
                try await startPhone(choice, microphone: microphone)
                return
            }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            // Nur Rahmen, Steuerleiste und rotes Symbol auslassen – Docks und andere Nimble-Fenster bleiben im Video
            // `windowNumber` ist Int; ungültige Werte überspringen (−1, beim Menüleisten-Symbol 2^32) –
            // `CGWindowID(_:)` würde dabei abstürzen
            let ownIDs = Set([frame?.windowNumber, pill?.windowNumber, statusItem?.button?.window?.windowNumber]
                .compactMap { $0.flatMap { CGWindowID(exactly: $0) } })
            // Das Menüleisten-Symbol zeichnet macOS selbst (kein eigenes Fenster in `content.windows`) – es bleibt
            // bei Aufnahmen mit Menüleiste sichtbar, wie bei anderen Aufnahme-Apps auch
            let hidden = content.windows.filter { ownIDs.contains($0.windowID) }
            guard let display = content.displays.first(where: { $0.displayID == choice.displayID }) ?? content.displays.first else {
                throw RecorderError.message("Kein Bildschirm gefunden.")
            }
            let filter: SCContentFilter
            var sourceRect: CGRect?
            let audioOnly = choice.mode == .audio
            if audioOnly && !microphone && !cfg.systemAudio {
                throw RecorderError.message("Für eine Tonaufnahme Mikrofon oder Systemton einschalten (Mikrofon freigegeben?).")
            }
            switch choice.mode {
            case .iphone:
                throw RecorderError.message("Kein iPhone gewählt.")
            case .audio:
                filter = SCContentFilter(display: display, excludingWindows: hidden)
            case .window:
                guard let id = choice.windowID, let w = content.windows.first(where: { $0.windowID == id }) else {
                    throw RecorderError.message("Das Fenster ist nicht mehr da.")
                }
                filter = SCContentFilter(desktopIndependentWindow: w)
            case .screen:
                filter = SCContentFilter(display: display, excludingWindows: hidden)
            case .area:
                filter = SCContentFilter(display: display, excludingWindows: hidden)
                let screenFrame = NSScreen.screens.first { $0.displayID == display.displayID }?.frame ?? choice.rect
                sourceRect = CGRect(x: choice.rect.minX - screenFrame.minX, y: screenFrame.maxY - choice.rect.maxY,
                                    width: choice.rect.width, height: choice.rect.height)
            }
            let scale = CGFloat(filter.pointPixelScale)
            let size = Self.outputSize(points: choice.rect.size, scale: scale)
            // Mit Bearbeitungsfenster: ohne Zeiger aufnehmen, Mausweg mitschreiben – Pfeil oder Zeigepunkt
            // zeichnet der Export ein. Ohne Fenster (gleich sichern) bleibt der Zeiger im Bild.
            let options = RecordingEngine.Options(width: size.width, height: size.height, systemAudio: cfg.systemAudio,
                                                  microphone: microphone, microphoneID: cfg.microphoneID,
                                                  hidesCursor: cfg.openEditor && !audioOnly, audioOnly: audioOnly)
            let engine = RecordingEngine(filter: filter, options: options, captureRect: choice.rect, raw: RecordingFiles.newRawURL())
            engine.sourceRect = sourceRect
            engine.onStop = { [weak self] error in
                guard let self, self.state == .recording else { return }
                self.stop(reason: "macOS hat die Aufnahme beendet (z. B. Ruhezustand, Bildschirm getrennt oder Fenster geschlossen). Bis dahin ist alles gesichert."
                          + (error.map { "\n\($0.localizedDescription)" } ?? ""))
            }
            engineBox = engine
            try await engine.start()
            guard state == .countdown else { _ = await engine.stop(); return }
            micName = microphone ? Microphones.name(for: cfg.microphoneID) : ""
            if options.hidesCursor {
                let p = PointerRecorder { [weak engine] in engine?.captureRect ?? .zero }
                p.start()
                pointer = p
            }
            recordingStarted(choice, systemAudio: options.systemAudio, microphone: microphone)
        } catch {
            engineBox = nil
            closePhone()
            frame?.close()
            frame = nil
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
            state = .idle
            pill?.set(.failed("Aufnahme ließ sich nicht starten: \((error as? RecorderError)?.text ?? error.localizedDescription)"))
            if let choice = self.choice { pill?.place(near: choice.rect) }
        }
    }

    /// iPhone: dieselbe Sitzung wie die Vorschau liefert Bild, Ton des iPhones und Mikrofon
    @available(macOS 15.0, *)
    private func startPhone(_ choice: RecordChoice, microphone: Bool) async throws {
        guard let source = phone?.source else { throw RecorderError.message("Das iPhone ist nicht mehr verbunden.") }
        let options = RecordingEngine.Options(width: 0, height: 0, systemAudio: cfg.systemAudio && source.hasAudio,
                                              microphone: microphone, microphoneID: cfg.microphoneID, phone: source)
        let engine = RecordingEngine(filter: nil, options: options, captureRect: choice.rect, raw: RecordingFiles.newRawURL())
        engine.onStop = { [weak self] error in
            guard let self, self.state == .recording else { return }
            self.stop(reason: "Die Aufnahme wurde beendet – das iPhone ist nicht mehr verbunden. Bis dahin ist alles gesichert."
                      + (error.flatMap { $0 is RecorderError ? nil : "\n\($0.localizedDescription)" } ?? ""))
        }
        engineBox = engine
        try await engine.start()
        guard state == .countdown else { _ = await engine.stop(); return }
        micName = microphone ? Microphones.name(for: cfg.microphoneID) : ""
        phone?.lower()
        recordingStarted(choice, systemAudio: options.systemAudio, microphone: microphone)
    }

    /// Größe des Videos: Pixel des Bereichs, höchstens 3840 × 2304 (H.264), gerade Zahlen
    nonisolated static func outputSize(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        var w = points.width * scale, h = points.height * scale
        let shrink = min(1, 3840 / max(w, 1), 2304 / max(h, 1))
        w *= shrink
        h *= shrink
        return (max(2, Int(w) / 2 * 2), max(2, Int(h) / 2 * 2))
    }

    private func recordingStarted(_ choice: RecordChoice, systemAudio: Bool, microphone: Bool) {
        state = .recording
        startedAt = Date()
        pausedTotal = 0
        pausedSince = nil
        stopReason = nil
        lastDiskCheck = Date()
        limitAt = TimeInterval(cfg.maxMinutes * 60)
        limitAskedAt = nil
        guard let pill else { return }
        pill.model.micOn = microphone
        pill.model.micName = micName
        pill.model.systemOn = systemAudio
        pill.model.micMuted = false
        pill.model.systemMuted = false
        pill.model.micChoice = cfg.microphoneID ?? "default"
        pill.model.devices = microphone ? Microphones.all : []
        if microphone {
            deviceObservers = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pill?.model.devices = Microphones.all }
                }
            }
        }
        pill.model.paused = false
        pill.model.time = "00:00"
        pill.set(.recording)
        pill.place(near: choice.rect)

        if cfg.keepAwake {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Nimble nimmt den Bildschirm auf" as CFString, &awake)
        }
        pill.model.levels.reset()
        if microphone || systemAudio {
            // Tonwelle in der Leiste: zehnmal pro Sekunde den höchsten Pegel seitdem
            levelTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state == .recording, #available(macOS 15.0, *), let engine = self.engine else { return }
                    let l = engine.takeLevels()
                    self.pill?.model.levels.push(mic: l.mic, system: l.system)
                }
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if choice.mode == .window, let id = choice.windowID {
            windowTracker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackWindow(id) }
            }
        }
    }

    // MARK: Während der Aufnahme

    private var elapsed: TimeInterval {
        let pausedNow = pausedSince.map { Date().timeIntervalSince($0) } ?? 0
        return Date().timeIntervalSince(startedAt) - pausedTotal - pausedNow
    }

    private func tick() {
        guard state == .recording, let pill else { return }
        let time = RecordingFiles.clock(elapsed)
        pill.model.time = time
        pill.model.blink.toggle()
        statusItem?.button?.attributedTitle = Self.statusTitle(time, paused: isPaused)

        if let asked = limitAskedAt {
            let left = LimitQuestion.answerTime - Date().timeIntervalSince(asked)
            if left <= 0 {
                stop(reason: "Höchstdauer erreicht und keine Antwort – die Aufnahme ist gesichert. Starte einfach eine neue.")
                return
            }
            let s = Int(left.rounded(.up))
            pill.model.limitQuestion?.autoStop = String(format: "%d:%02d", s / 60, s % 60)
        } else if cfg.maxMinutes > 0, limitAt > 0, elapsed >= limitAt {
            askAboutLimit()
        }
        if Date().timeIntervalSince(lastDiskCheck) > 10 {
            lastDiskCheck = Date()
            if let free = RecordingFiles.freeBytes(at: RecordingFiles.workFolder), free < 2_000_000_000 {
                stop(reason: "Der Speicherplatz wird knapp – die Aufnahme wurde vorsorglich beendet und gesichert.")
            }
        }
    }

    /// Fenster-Aufnahme: Rahmen und Zeiger folgen dem Fenster
    private func trackWindow(_ id: CGWindowID) {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? [String: Any],
              let r = CGRect(dictionaryRepresentation: b as CFDictionary) else {
            frame?.setVisible(false)
            return
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let rect = CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        let onScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
        frame?.setVisible(onScreen)
        guard rect != choice?.rect else { return }
        choice?.rect = rect
        frame?.move(to: rect)
        if #available(macOS 15.0, *) { engine?.captureRect = rect }
    }

    func togglePause() {
        guard state == .recording else { return }
        if #available(macOS 15.0, *), let engine {
            if let since = pausedSince {
                pausedTotal += Date().timeIntervalSince(since)
                pausedSince = nil
                engine.resume()
                pointer?.resume()
            } else {
                pausedSince = Date()
                engine.pause()
                pointer?.pause()
            }
        }
        pill?.model.paused = isPaused
        frame?.apply(paused: isPaused)
        statusItem?.button?.attributedTitle = Self.statusTitle(RecordingFiles.clock(elapsed), paused: isPaused)
    }

    /// Höchstdauer erreicht: fragen statt einfach aufzuhören. Die Aufnahme läuft weiter, bis eine Antwort kommt –
    /// ohne Antwort wird nach `LimitQuestion.answerTime` gesichert.
    private func askAboutLimit() {
        guard #available(macOS 15.0, *), let engine, let pill else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: engine.raw.path)[.size] as? Int64) ?? 0
        let folder = RecordingFiles.workFolder
        let volume = (try? folder.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? "Mac"
        pill.model.limitQuestion = LimitQuestion(elapsed: elapsed, soFar: size, nextMinutes: cfg.maxMinutes,
                                                 free: RecordingFiles.freeBytes(at: folder), volume: volume)
        limitAskedAt = Date()
    }

    /// „Weiter aufnehmen“: nach weiteren `maxMinutes` wieder fragen
    func continuePastLimit() {
        guard state == .recording, limitAskedAt != nil else { return }
        limitAskedAt = nil
        limitAt = elapsed + TimeInterval(max(cfg.maxMinutes, 1) * 60)
        pill?.model.limitQuestion = nil
    }

    /// Mikrofon oder Systemton während der Aufnahme stumm schalten und wieder ein
    func toggleMute(mic: Bool) {
        guard state == .recording, #available(macOS 15.0, *), let engine, let model = pill?.model else { return }
        guard mic ? model.micOn : model.systemOn else { return }
        let muted = !engine.isMuted(mic: mic)
        engine.setMuted(muted, mic: mic)
        if mic { model.micMuted = muted } else { model.systemMuted = muted }
    }

    /// Anderes Mikrofon, ohne die Aufnahme zu unterbrechen ("default" = Standard von macOS)
    private func switchMicrophone(to choice: String) {
        guard state == .recording, #available(macOS 15.0, *), let engine, let model = pill?.model, model.micOn,
              choice != model.micChoice else { return }
        let id: String? = choice == "default" ? nil : choice
        let previous = model.micChoice
        model.micChoice = choice
        Task { [weak self] in
            do {
                try await engine.switchMicrophone(to: id)
                guard let self else { return }
                self.micName = Microphones.name(for: id)
                model.micName = self.micName
                self.store.config.recorder.microphoneID = id    // nächste Aufnahme startet mit diesem Mikrofon
            } catch {
                model.micChoice = previous
                model.note = "Mikrofon ließ sich nicht wechseln: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Menüleiste: roter Punkt mit Laufzeit

    private func showStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.attributedTitle = Self.statusTitle("00:00", paused: false)
        let menu = NSMenu()
        let pause = NSMenuItem(title: "Pause", action: #selector(RecorderMenuTarget.pause), keyEquivalent: "")
        let stop = NSMenuItem(title: "Aufnahme beenden und sichern", action: #selector(RecorderMenuTarget.stop), keyEquivalent: "")
        pause.target = RecorderMenuTarget.shared
        stop.target = RecorderMenuTarget.shared
        menu.addItem(pause)
        menu.addItem(stop)
        menu.delegate = RecorderMenuTarget.shared
        item.menu = menu
        statusItem = item
    }

    private static func statusTitle(_ time: String, paused: Bool) -> NSAttributedString {
        let s = NSMutableAttributedString(string: paused ? "❚❚ " : "● ", attributes: [
            .foregroundColor: paused ? NSColor.systemOrange : NSColor.systemRed,
            .font: NSFont.systemFont(ofSize: 12, weight: .bold)
        ])
        s.append(NSAttributedString(string: time, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]))
        return s
    }

    // MARK: Beenden und Sichern

    func stop(reason: String? = nil) {
        guard state == .recording else { return }
        state = .finishing
        stopReason = reason
        ticker?.invalidate()
        ticker = nil
        levelTimer?.invalidate()
        levelTimer = nil
        windowTracker?.invalidate()
        windowTracker = nil
        deviceObservers.forEach(NotificationCenter.default.removeObserver)
        deviceObservers = []
        let pointer = self.pointer
        self.pointer = nil
        pointer?.stop()
        if awake != 0 {
            IOPMAssertionRelease(awake)
            awake = 0
        }
        frame?.close()
        frame = nil
        closePhone()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
        pill?.model.note = reason
        pill?.set(.finishing)

        guard #available(macOS 15.0, *), let engine else { state = .idle; return }
        let folder = RecordingFiles.targetFolder(cfg)
        let audioOnly = choice?.mode == .audio
        // Ohne Zeiger aufgenommen: immer ins Fenster. Nur Ton: gleich sichern (der Editor braucht ein Bild).
        let openEditor = !audioOnly && (cfg.openEditor || pointer != nil)
        Task {
            let ok = await engine.stop()
            self.engineBox = nil
            let raw = engine.raw
            if !ok {
                try? FileManager.default.removeItem(at: raw)
                self.finished(.failure(audioOnly ? "Es wurde kein Ton aufgenommen." : "Es wurde kein Bild aufgenommen."), openEditor: false)
                return
            }
            // Mit Fenster: als Vorlage im Arbeitsordner, Format & Co. wählt man beim Export.
            // Ohne: gleich in Originalqualität in den Zielordner.
            let target = openEditor ? RecordingFiles.newMasterURL() : RecordingFiles.targetURL(in: folder, ext: audioOnly ? "m4a" : "mp4")
            do {
                try await RecordingFiles.finish(raw: raw, to: target)
                try? FileManager.default.removeItem(at: raw)
                if openEditor, let start = engine.sessionStartSeconds, let track = pointer?.finish(sessionStart: start) {
                    try? track.save(for: target)
                }
                self.finished(.success(target), openEditor: openEditor)
            } catch {
                // Nichts verlieren: Roh-Datei in den Zielordner legen
                let fallback = RecordingFiles.targetURL(in: folder, ext: "mov")
                try? FileManager.default.moveItem(at: raw, to: fallback)
                self.finished(.failure("Fertigstellen fehlgeschlagen (\(error.localizedDescription)). Die Rohaufnahme liegt unter „\(fallback.lastPathComponent)“."),
                              openEditor: false)
            }
        }
    }

    private enum Outcome { case success(URL), failure(String) }

    private func finished(_ outcome: Outcome, openEditor: Bool) {
        state = .idle
        guard let pill else { return }
        switch outcome {
        case .success(let url):
            if openEditor {
                pill.close()
                VideoEditorWindow.open(url, isDraft: true)
            } else {
                pill.model.transcript = nil
                pill.set(.saved(url))
                if url.pathExtension.lowercased() != "m4a" { NotificationCenter.default.post(name: .nimbleVideoSaved, object: url) }
            }
        case .failure(let text):
            pill.set(.failed(text))
        }
    }

    // MARK: Transkript einer Tonaufnahme

    /// Schreibt die fertige Tonaufnahme ab: „… Transkript.txt“ daneben, Fortschritt in der Leiste
    private func transcribe(_ url: URL, language: String) {
        guard #available(macOS 26.0, *), let pill else { return }
        if case .running = pill.model.transcript { return }
        Transcript.savedLanguage = language
        pill.holdOpen()
        pill.model.transcript = .running(0)
        Task {
            do {
                if try await Transcript.needsDownload(language) {
                    guard Transcript.askToDownload(language) else {
                        pill.model.transcript = nil
                        pill.scheduleClose()
                        return
                    }
                    try await Transcript.download(language)
                }
                let result = try await Transcript.transcribeFile(url, language: language) { p in
                    Task { @MainActor in
                        if case .running = pill.model.transcript { pill.model.transcript = .running(p) }
                    }
                }
                let target = Transcript.targetURL(besides: url) { url.deletingLastPathComponent() }
                try result.text.write(to: target, atomically: true, encoding: .utf8)
                pill.model.transcript = .done(target, found: result.found)
            } catch {
                pill.model.transcript = .failed("Transkript fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Nach Absturz

    /// Vom letzten Mal übrig (Absturz, Stromausfall, Nimble beendet während Aufnahme oder Export):
    /// Roh-Dateien fertigstellen, nicht exportierte Vorlagen in den Zielordner legen
    private func recoverLeftovers() {
        var files = RecordingFiles.leftovers().filter { !VideoEditorWindow.openDrafts.contains($0) }
        RecordingFiles.removeOrphanPointerFiles()
        // Vorlagen mit Mausweg (ohne Zeiger aufgenommen): wieder im Fenster öffnen – erst der Export zeichnet den Zeiger
        for draft in files where draft.pathExtension == "mp4" && PointerTrack.load(for: draft) != nil {
            VideoEditorWindow.open(draft, isDraft: true)
        }
        files.removeAll { $0.pathExtension == "mp4" && PointerTrack.load(for: $0) != nil }
        guard !files.isEmpty else { return }
        let folder = RecordingFiles.targetFolder(cfg)
        Task {
            var saved: [URL] = []
            for raw in files {
                let date = (try? raw.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
                let hasVideo = raw.pathExtension == "mov" ? await RecordingFiles.hasVideo(raw) : true
                let audioOnly = !hasVideo
                let target = RecordingFiles.targetURL(in: folder, date: date, suffix: " (wiederhergestellt)", ext: audioOnly ? "m4a" : "mp4")
                if raw.pathExtension == "mp4" {
                    if (try? FileManager.default.moveItem(at: raw, to: target)) != nil { saved.append(target) }
                    continue
                }
                do {
                    try await RecordingFiles.finish(raw: raw, to: target)
                    try? FileManager.default.removeItem(at: raw)
                    saved.append(target)
                } catch {
                    let size = (try? raw.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    if size < 200_000 {
                        try? FileManager.default.removeItem(at: raw)   // nur Dateikopf, kein Bild
                    } else {
                        let fallback = RecordingFiles.uniqueURL(target.deletingPathExtension().appendingPathExtension("mov"))
                        try? FileManager.default.moveItem(at: raw, to: fallback)
                        saved.append(fallback)
                    }
                }
            }
            guard let last = saved.last, self.state == .idle else { return }
            let pill = RecordingPill()
            pill.model.onEdit = { url in pill.close(); VideoEditorWindow.open(url) }
            pill.model.onClose = { pill.close() }
            pill.model.onTranscript = { [weak self] url, language in self?.transcribe(url, language: language) }
            pill.model.note = saved.count == 1 ? "Eine abgebrochene Aufnahme wurde wiederhergestellt."
                                               : "\(saved.count) abgebrochene Aufnahmen wurden wiederhergestellt."
            self.pill = pill
            pill.set(.saved(last))
            let vf = NSScreen.mainVisibleFrame
            pill.place(near: CGRect(x: vf.midX - 1, y: vf.maxY - 1, width: 2, height: 2))
        }
    }

    // MARK: Hinweise

    private func alert(_ text: String, info: String, openSettings: Bool = false) {
        let a = NSAlert()
        a.messageText = text
        a.informativeText = info
        if openSettings {
            a.addButton(withTitle: "Systemeinstellungen öffnen")
            a.addButton(withTitle: "Später")
        }
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn, openSettings { ScreenCapture.openPrivacySettings() }
    }
}

enum RecorderError: Error {
    case message(String)
    var text: String { if case .message(let s) = self { return s }; return "" }
}

/// Ziel für das Menü des roten Aufnahme-Symbols
@MainActor
final class RecorderMenuTarget: NSObject, NSMenuDelegate {
    static let shared = RecorderMenuTarget()

    @objc func pause() { ScreenRecorder.shared.togglePause() }
    @objc func stop() { ScreenRecorder.shared.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.first?.title = ScreenRecorder.shared.isPaused ? "Fortsetzen" : "Pause"
    }
}
