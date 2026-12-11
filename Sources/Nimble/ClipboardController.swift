import AppKit
import SwiftUI
import Combine

/// Modul „Zwischenablage“: Verlauf, angeheftete Einträge, #Kürzel und das Suchfenster.
@MainActor
final class ClipboardController: NSObject, NSSearchFieldDelegate {
    private let dockStore: DockStore
    let store: ClipboardStore
    private lazy var model = ClipPanelModel(store: store)

    private var enabled = false
    private var pollTimer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var ignoreChangeCount: Int?

    private var panel: ClipboardPanel?
    private var searchField: NSSearchField?
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?

    // Doppeltipp und Kürzel-Erweiterung
    private var globalKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var doubleTap = DoubleTapDetector()
    private var typed = ""
    private var hotKeySignature = ""
    private var jumpSignature = ""
    private var resizeStartFrame: NSRect?

    // Kachel „Kürzel“ am Bildschirmrand
    private var tilePanel: DockPanel?
    private var tileHost: NSHostingView<AnyView>?
    private var tileWatch: Set<AnyCancellable> = []
    // Aufnahme eines App-Kürzels: Maustasten mithören
    private var recordWatch: AnyCancellable?
    private var recordMouseMonitors: [Any] = []
    // Bildschirmfotos
    private let screenshotWatcher = ScreenshotWatcher()
    private var screenshotSignature = ""
    /// Während eines eigenen Dialogs (App wählen) nicht automatisch schließen
    private var suppressAutoClose = false

    /// Von außen gesetzt (AppDelegate): Einstellungen öffnen, Dateien in die Ablage legen
    var openSettings: (() -> Void)?
    var putFilesInShelf: (([URL]) -> Void)?

    static let defaultSize = NSSize(width: 1140, height: 540)
    static let minSize = NSSize(width: 820, height: 380)

    private var cfg: ClipboardConfig { dockStore.config.clipboard }

    /// Nur für Prüfprogramme: öffnet das Fenster, ohne `sync()` – also ohne die echte
    /// Zwischenablage abzuhören, ohne Kürzel und ohne Tastatur-Beobachtung in anderen Apps.
    private let testMode: Bool

    /// `store` und `testMode` nur für Prüfprogramme ändern (Testordner statt der echten Zwischenablage)
    init(dockStore: DockStore, store: ClipboardStore? = nil, testMode: Bool = false) {
        self.dockStore = dockStore
        self.store = store ?? .shared
        self.testMode = testMode
        super.init()
        // Gesicherte Aufnahmen und exportierte Videos landen im Verlauf bei den Bildern
        NotificationCenter.default.addObserver(forName: .nimbleVideoSaved, object: nil, queue: .main) { [weak self] note in
            guard let url = note.object as? URL else { return }
            MainActor.assumeIsolated {
                guard let self, self.enabled else { return }
                Task { await self.store.addVideo(url) }
            }
        }
    }

    // MARK: Ein/aus

    func sync() {
        let shouldRun = dockStore.config.modules.clipboard
        let searchSize = Self.searchFontSize(cfg.fontScale)
        if let field = searchField, field.font?.pointSize != searchSize {
            field.font = .systemFont(ofSize: searchSize)
        }
        store.historyLimit = Int(cfg.historyLimit)
        store.pageCount = min(max(cfg.pinPages, 1), 10)
        if shouldRun && !enabled {
            enabled = true
            store.loadIfNeeded()
            lastChangeCount = NSPasteboard.general.changeCount
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
            pollTimer?.tolerance = 0.2
        } else if !shouldRun && enabled {
            enabled = false
            pollTimer?.invalidate()
            pollTimer = nil
            close(paste: nil)
            store.save()
        }
        updateHotKey()
        updateJumpHotKeys()
        updateMonitors()
        updateScreenshots()
        syncTile()
    }

    // MARK: Bildschirmfotos

    private func updateScreenshots() {
        let shot = cfg.screenshot
        let combo = enabled ? shot.hotKey : nil
        let sig = combo.map(\.signature) ?? "none"
        if sig != screenshotSignature {
            screenshotSignature = sig
            if let combo {
                HotKeyManager.shared.set(group: "screenshot", bindings: [
                    .init(combo: combo) { [weak self] in self?.takeScreenshot() }
                ])
            } else {
                HotKeyManager.shared.clear(group: "screenshot")
            }
        }
        if enabled && shot.parkSystemScreenshots {
            screenshotWatcher.onScreenshot = { [weak self] url in self?.park(screenshot: url) }
            screenshotWatcher.start()
        } else {
            screenshotWatcher.stop()
        }
    }

    /// Bildschirmfoto mit Nimble: Bereich wählen → (Bearbeiten) → Zwischenablage
    func takeScreenshot() {
        guard enabled else { return }
        if panel?.isVisible == true { close(paste: nil) }
        ScreenCapture.captureArea(freeze: cfg.screenshot.freeze) { [weak self] image in
            guard let self, let image else { return }
            if self.cfg.screenshot.openEditor {
                ImageEditorWindow.open(image: image, title: "Bildschirmfoto") { [weak self] rep in self?.copyImage(rep) }
            } else if let rep = Self.bitmap(from: image) {
                self.copyImage(rep)
            }
        }
    }

    /// Bild in die Zwischenablage (der Verlauf übernimmt es wie jedes kopierte Bild)
    func copyImage(_ rep: NSBitmapImageRep) {
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func bitmap(from image: NSImage) -> NSBitmapImageRep? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = image.size
        return rep
    }

    /// Bildschirmfoto von macOS in den Verlauf übernehmen (die Datei bleibt, wo sie ist)
    private func park(screenshot url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let png: Data
        var pixels = NSSize.zero
        if let rep = NSBitmapImageRep(data: data) {
            pixels = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            png = url.pathExtension.lowercased() == "png" ? data : (rep.representation(using: .png, properties: [:]) ?? data)
        } else {
            return
        }
        store.loadIfNeeded()
        store.addImage(png: png, pixelSize: pixels, source: "Bildschirmfoto")
        if panel?.isVisible == true { model.rebuild() }
    }

    // MARK: Aktionen aus dem Rechtsklick-Menü

    private func applyTextAction(_ action: TextAction, to item: ClipItem) {
        let result = action.apply(item.text)
        guard result != item.text else { model.flash("Keine Änderung nötig"); return }
        put(text: result)
        model.flash("Umgewandelt und kopiert")
    }

    /// Text oben in den Verlauf und in die Zwischenablage
    private func put(text: String) {
        store.addText(text, source: "Nimble")
        write(ClipItem(kind: .text, text: text))
        model.selectNewestText()
    }

    private func recognizeText(in item: ClipItem) {
        guard let image = store.image(for: item), let cg = TextRecognizer.cgImage(image) else { NSSound.beep(); return }
        model.flash("Text wird erkannt …")
        Task { [weak self] in
            let text = await TextRecognizer.recognize(cg)
            guard let self else { return }
            if text.isEmpty {
                self.model.flash("Kein Text gefunden")
            } else {
                self.put(text: text)
                let lines = text.split(separator: "\n").count
                self.model.flash(lines == 1 ? "Text erkannt und kopiert (1 Zeile)" : "Text erkannt und kopiert (\(lines) Zeilen)")
            }
        }
    }

    private func editImage(_ item: ClipItem) {
        guard let image = store.image(for: item) else { NSSound.beep(); return }
        close(paste: nil, restoreFocus: false)
        ImageEditorWindow.open(image: image) { [weak self] rep in self?.copyImage(rep) }
    }

    private func putInShelf(_ item: ClipItem) {
        guard let data = store.imageData(for: item), let job = try? ShelfWork.jobFolder() else { NSSound.beep(); return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        let url = job.appendingPathComponent("Bild \(f.string(from: item.date)).png")
        guard (try? data.write(to: url, options: .atomic)) != nil else { NSSound.beep(); return }
        close(paste: nil, restoreFocus: false)
        putFilesInShelf?([url])
    }

    /// Kürzel „zu App springen“ anmelden
    private func updateJumpHotKeys() {
        let jumps = enabled ? cfg.appJumps.filter { $0.hotKey != nil } : []
        let sig = jumps.map { "\($0.bundleID)-\($0.hotKey!.signature)" }.joined(separator: ",")
        guard sig != jumpSignature else { return }
        jumpSignature = sig
        if jumps.isEmpty {
            HotKeyManager.shared.clear(group: "appjump")
        } else {
            HotKeyManager.shared.set(group: "appjump", bindings: jumps.map { jump in
                .init(combo: jump.hotKey!) { [weak self] in
                    self?.jump(to: jump.bundleID)
                }
            })
        }
    }

    private func jump(to bundleID: String) {
        if panel?.isVisible == true { close(paste: nil) }
        AppJumper.jump(to: bundleID)
    }

    private func updateHotKey() {
        let combo = enabled ? cfg.hotKey : nil
        let sig = combo.map(\.signature) ?? "none"
        guard sig != hotKeySignature else { return }
        hotKeySignature = sig
        if let combo {
            HotKeyManager.shared.set(group: "clipboard", bindings: [
                .init(combo: combo) { [weak self] in self?.toggle() }
            ])
        } else {
            HotKeyManager.shared.clear(group: "clipboard")
        }
    }

    private func updateMonitors() {
        let wantTap = enabled && cfg.doubleTapKey != nil
        let wantKeys = wantTap || (enabled && cfg.expandAbbreviations)

        if wantKeys, globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.globalKeyDown(event) }
            }
        } else if !wantKeys, let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
            typed = ""
        }

        // Ein Klick zwischen den beiden Tipps zählt nicht als Doppeltipp
        if wantTap, globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.doubleTap.reset() }
            }
        } else if !wantTap, let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
            doubleTap.reset()
        }

        // Sondertaste doppelt tippen: auch in Nimbles eigenen Fenstern (dort schließt es die Zwischenablage)
        let wantFlags = enabled && cfg.doubleTapKey.map(DoubleTapDetector.isModifier) == true
        if wantFlags, globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.flagsChanged(event) }
            }
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.flagsChanged(event) }
                return event
            }
        } else if !wantFlags, globalFlagsMonitor != nil {
            for m in [globalFlagsMonitor, localFlagsMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(m) }
            globalFlagsMonitor = nil
            localFlagsMonitor = nil
            doubleTap.reset()
        }
    }

    // MARK: Zwischenablage beobachten

    private var lastPurge = Date.distantPast

    /// Alte Einträge löschen (Angeheftetes bleibt immer)
    private func purgeOld() {
        lastPurge = Date()
        store.purge(textDays: cfg.textRetentionDays, imageHours: cfg.imageRetentionHours)
    }

    private func poll() {
        if Date().timeIntervalSince(lastPurge) > 300 { purgeOld() }
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        if let ignore = ignoreChangeCount, ignore == count { return }
        capture(pb)
    }

    private func capture(_ pb: NSPasteboard) {
        let types = pb.types ?? []
        let raw = Set(types.map(\.rawValue))
        // Passwörter & Co. markieren ihre Einträge – die bleiben draußen
        let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                      "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]
        if secret.contains(where: raw.contains) { return }
        let front = NSWorkspace.shared.frontmostApplication
        if let bid = front?.bundleIdentifier, cfg.excludedApps.contains(bid) { return }
        if types.contains(.fileURL) { return }     // Dateien aus dem Finder

        let source = front?.localizedName
        if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.addText(s, source: source)
        } else if cfg.keepImages, types.contains(.png) || types.contains(.tiff) {
            var png = pb.data(forType: .png)
            var size = NSSize.zero
            if let data = png ?? pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: data) {
                size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
                if png == nil { png = rep.representation(using: .png, properties: [:]) }
            }
            if let png, png.count < 40_000_000 { store.addImage(png: png, pixelSize: size, source: source) }
        }
        if panel?.isVisible == true { model.rebuild() }
    }

    // MARK: Fenster

    func toggle() {
        if panel?.isVisible == true { close(paste: nil) } else { open() }
    }

    func open() {
        guard enabled || testMode else { return }
        store.loadIfNeeded()
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { previousApp = front }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        model.query = ""
        searchField?.stringValue = ""
        purgeOld()
        model.accessibilityMissing = cfg.pasteDirectly && !AXIsProcessTrusted()
        model.shelfAvailable = dockStore.config.modules.shelf
        model.rebuild()
        model.resetFocus()

        // Auf dem Bildschirm mit der Maus, im oberen Drittel
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.minY + vf.height * 0.62 - size.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        installKeyMonitor()
    }

    private func makePanel() -> ClipboardPanel {
        let panel = ClipboardPanel()
        let d = UserDefaults.standard
        let w = d.double(forKey: "clipWindowWidth"), h = d.double(forKey: "clipWindowHeight")
        panel.setContentSize(NSSize(width: max(w > 0 ? w : Self.defaultSize.width, Self.minSize.width),
                                    height: max(h > 0 ? h : Self.defaultSize.height, Self.minSize.height)))
        panel.minSize = Self.minSize
        NotificationCenter.default.addObserver(self, selector: #selector(panelResized(_:)),
                                               name: NSWindow.didEndLiveResizeNotification, object: panel)
        let bounds = NSRect(origin: .zero, size: panel.frame.size)

        let effect = NSVisualEffectView(frame: bounds)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]
        effect.maskImage = Self.roundedMask(radius: 16)

        let field = NSSearchField(frame: NSRect(x: 14, y: bounds.height - 50, width: bounds.width - 28, height: 34))
        field.placeholderString = "Zwischenablage durchsuchen …  oder #kürzel"
        field.font = .systemFont(ofSize: Self.searchFontSize(cfg.fontScale))
        field.focusRingType = .none
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.delegate = self
        field.autoresizingMask = [.width, .minYMargin]
        field.sendsSearchStringImmediately = true
        searchField = field

        let list = ClipHostingView(rootView: ClipFontScaled(dockStore: dockStore, content: ClipListView(model: model, store: store) { [weak self] item in
            self?.activate(item)
        }))
        model.onFocusField = { [weak self] placeholder in self?.focusField(placeholder: placeholder) }
        model.onFocusSearch = { [weak self] in
            guard let self, let field = self.searchField else { return }
            self.panel?.makeFirstResponder(field)
        }
        model.onResizeWindow = { [weak self] delta in self?.resizePanel(by: delta) }
        model.onEndResizeWindow = { [weak self] in
            self?.resizeStartFrame = nil
            self?.saveSize()
        }
        model.onCloseWindow = { [weak self] in self?.close(paste: nil) }
        model.onJump = { [weak self] bundleID in self?.jump(to: bundleID) }
        model.onChooseOtherApp = { [weak self] in self?.chooseOtherApp() }
        model.onTextAction = { [weak self] item, action in self?.applyTextAction(action, to: item) }
        model.onRecognizeText = { [weak self] item in self?.recognizeText(in: item) }
        model.onEditImage = { [weak self] item in self?.editImage(item) }
        model.onToShelf = { [weak self] item in self?.putInShelf(item) }
        model.onClearHistory = { [weak self] pictures in self?.confirmClear(pictures: pictures) }
        model.onOpenSettings = { [weak self] in
            self?.close(paste: nil, restoreFocus: false)
            self?.openSettings?()
        }
        // Klick in eine andere App → Fenster schließen (ohne die vorige App wieder nach vorn zu holen)
        NotificationCenter.default.addObserver(self, selector: #selector(panelResignedKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: panel)
        recordWatch = model.$recordingJumpID
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] recording in self?.listenForMouseButtons(recording) }
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 60)
        list.autoresizingMask = [.width, .height]

        effect.addSubview(field)
        effect.addSubview(list)
        panel.contentView = effect
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    /// Während ein App-Kürzel aufgenommen wird, zählt auch eine Maustaste oder Touchpad-Geste (allein oder mit ⌃/⌥/⌘)
    private func listenForMouseButtons(_ on: Bool) {
        recordMouseMonitors.forEach(NSEvent.removeMonitor)
        recordMouseMonitors.removeAll()
        guard on else { TrackpadGestures.shared.stopRecording(); return }
        // Touchpad-Geste zählt ebenfalls (allein oder mit ⌃ ⌥ ⇧ ⌘)
        TrackpadGestures.shared.startRecording { [weak self] gesture, mods in
            guard let self, self.model.recordingJumpID != nil else { return }
            self.model.record(HotKeyCombo(gesture: gesture, modifiers: mods))
        }
        let take: @MainActor (NSEvent) -> Void = { [weak self] event in
            guard let self, self.model.recordingJumpID != nil else { return }
            if let combo = HotKeyCombo(event: event) { self.model.record(combo) } else { NSSound.beep() }
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown, handler: { event in
            MainActor.assumeIsolated { take(event) }
            return nil
        }) { recordMouseMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown, handler: { event in
            MainActor.assumeIsolated { take(event) }
        }) { recordMouseMonitors.append(global) }
    }

    // MARK: Größe

    private func resizePanel(by delta: CGSize) {
        guard let panel else { return }
        let start = resizeStartFrame ?? panel.frame
        resizeStartFrame = start
        let maxSize = panel.screen?.visibleFrame.size ?? NSSize(width: 4000, height: 3000)
        let w = min(max(start.width + delta.width, Self.minSize.width), maxSize.width)
        let h = min(max(start.height + delta.height, Self.minSize.height), maxSize.height)
        panel.setFrame(NSRect(x: start.minX, y: start.maxY - h, width: w, height: h), display: true)
    }

    @objc private func panelResized(_ note: Notification) { saveSize() }

    private func saveSize() {
        guard let panel else { return }
        UserDefaults.standard.set(Double(panel.frame.width), forKey: "clipWindowWidth")
        UserDefaults.standard.set(Double(panel.frame.height), forKey: "clipWindowHeight")
    }

    /// „Andere App …“: Auswahl im Programme-Ordner. Das Fenster tritt dafür kurz zurück.
    private func chooseOtherApp() {
        guard let panel else { return }
        let level = panel.level
        panel.level = .normal
        NSApp.activate(ignoringOtherApps: true)
        let open = NSOpenPanel()
        open.title = "App wählen, zu der ein Kürzel springt"
        open.prompt = "Hinzufügen"
        open.allowedContentTypes = [.applicationBundle]
        open.directoryURL = URL(fileURLWithPath: "/Applications")
        suppressAutoClose = true
        let result = open.runModal()
        suppressAutoClose = false
        panel.level = level
        panel.makeKeyAndOrderFront(nil)
        guard result == .OK, let url = open.url, let bid = Bundle(url: url)?.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        model.addJump(bundleID: bid, name: name)
    }

    /// Rückfrage mit „Löschen“/„Abbrechen“. Das Fenster tritt dafür kurz zurück und bleibt offen.
    private func askToDelete(_ alert: NSAlert, in panel: NSPanel) -> Bool {
        alert.addButton(withTitle: "Löschen")
        alert.addButton(withTitle: "Abbrechen")
        alert.buttons.first?.hasDestructiveAction = true
        let level = panel.level
        panel.level = .normal
        NSApp.activate(ignoringOtherApps: true)
        suppressAutoClose = true
        let result = alert.runModal()
        suppressAutoClose = false
        panel.level = level
        panel.makeKeyAndOrderFront(nil)
        return result == .alertFirstButtonReturn
    }

    /// ⌘⌫ auf einem Eintrag: nie ohne Rückfrage löschen
    private func confirmDelete(_ item: ClipItem) {
        guard let panel else { return }
        let pinned = store.isPinned(item.id)
        let name = item.title.isEmpty ? (item.hasPicture ? "" : item.preview) : item.title
        let alert = NSAlert()
        alert.messageText = pinned ? "Pin löschen?" : (item.hasPicture ? "Eintrag aus dem Verlauf löschen?" : "Text aus dem Verlauf löschen?")
        var info = name.isEmpty ? "Der Eintrag " : "„\(name.count > 80 ? String(name.prefix(80)) + " …" : name)“ "
        info += pinned ? "verschwindet von der Pinnwand." : "verschwindet aus dem Verlauf."
        if item.kind == .video { info += " Die Videodatei bleibt auf dem Mac." }
        alert.informativeText = info
        guard askToDelete(alert, in: panel) else { return }
        if model.editingID == item.id { model.deleteEditing() } else { store.delete(item.id); model.rebuild() }
    }

    /// „Texte leeren …“ / „Bilder & Videos leeren …“ unten im Fenster – erst nach Rückfrage
    private func confirmClear(pictures: Bool) {
        guard let panel else { return }
        let count = store.history.filter { $0.hasPicture == pictures }.count
        guard count > 0 else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = pictures ? "Bilder und Videos aus dem Verlauf löschen?" : "Texte aus dem Verlauf löschen?"
        let what = count == 1 ? "1 Eintrag verschwindet" : "\(count) Einträge verschwinden"
        alert.informativeText = (pictures
            ? "\(what) aus der Spalte „Bilder“. Videodateien bleiben auf dem Mac."
            : "\(what) aus der Spalte „Texte“.")
            + " Die Pinnwand bleibt, wie sie ist."
        guard askToDelete(alert, in: panel) else { return }
        if let id = model.editingID, store.item(id: id)?.hasPicture == pictures, !store.isPinned(id) {
            model.closeEditor()
        }
        store.clearHistory(pictures: pictures)
        model.rebuild()
        model.flash(pictures ? "Bilder und Videos gelöscht" : "Texte gelöscht")
    }

    // MARK: Kachel „Kürzel“ am Bildschirmrand

    /// Breite der Kachel wächst mit der Schriftgröße mit
    static func tileWidth(_ scale: Double) -> CGFloat { (240 * min(max(scale, 0.8), 1.6)).rounded() }
    static func searchFontSize(_ scale: Double) -> CGFloat { (17 * min(max(scale, 0.8), 1.6)).rounded() }

    private func syncTile() {
        guard enabled, cfg.shortcutTile else {
            tilePanel?.orderOut(nil)
            return
        }
        let panel = tilePanel ?? makeTile()
        tilePanel = panel
        fitTile()
        let size = panel.frame.size
        if let x = cfg.tileX, let y = cfg.tileY,
           NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: x + 20, y: y - 20)) }) {
            if abs(panel.topLeft.x - x) > 0.5 || abs(panel.topLeft.y - y) > 0.5 {
                panel.setTopLeft(NSPoint(x: x, y: y))
            }
        } else if !panel.isVisible {
            let vf = NSScreen.mainVisibleFrame
            // rechts am Rand, mittig
            panel.setTopLeft(NSPoint(x: vf.maxX - size.width - 10, y: vf.midY + size.height / 2))
        }
        panel.orderFrontRegardless()
    }

    private func makeTile() -> DockPanel {
        let panel = DockPanel(dockID: UUID())
        panel.level = .floating
        panel.hasShadow = true
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        let effect = NSVisualEffectView(frame: root.bounds)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: 14)
        effect.autoresizingMask = [.width, .height]
        root.addSubview(effect)
        let host = NSHostingView(rootView: AnyView(
            ShortcutSheetView(model: model, dockStore: dockStore, clips: store, inTile: true,
                              onJump: { AppJumper.jump(to: $0) })
        ))
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        tileHost = host
        panel.contentView = root
        panel.onMoved = { [weak self] point in self?.saveTilePosition(point) }

        // Größe nachführen, wenn sich Inhalte ändern (neue Kürzel, Textbausteine)
        store.$pinned.map { _ in () }
            .merge(with: dockStore.$config.map { _ in () })
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in self?.fitTile() }
            .store(in: &tileWatch)
        return panel
    }

    private func fitTile() {
        guard let panel = tilePanel, let host = tileHost else { return }
        host.layoutSubtreeIfNeeded()
        let maxH = (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let h = min(max(host.fittingSize.height, 90), maxH * 0.85)
        let w = Self.tileWidth(cfg.fontScale)
        guard abs(panel.frame.height - h) > 0.5 || abs(panel.frame.width - w) > 0.5 else { return }
        let topLeft = panel.topLeft
        panel.suppressMoveCallback = true
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - h, width: w, height: h), display: true)
        panel.suppressMoveCallback = false
    }

    private func saveTilePosition(_ point: NSPoint) {
        guard dockStore.config.clipboard.tileX != Double(point.x) || dockStore.config.clipboard.tileY != Double(point.y) else { return }
        dockStore.config.clipboard.tileX = Double(point.x)
        dockStore.config.clipboard.tileY = Double(point.y)
    }

    /// Eingabefeld im Fenster (z. B. Titel im Editor) in den Vordergrund holen,
    /// sobald SwiftUI es angelegt hat
    private func focusField(placeholder: String) {
        Task { @MainActor [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard let self, let panel = self.panel, let root = panel.contentView else { return }
                if let field = Self.findField(in: root, placeholder: placeholder) {
                    panel.makeFirstResponder(field)
                    return
                }
            }
        }
    }

    private static func findField(in view: NSView, placeholder: String) -> NSTextField? {
        if let field = view as? NSTextField, !(field is NSSearchField), field.isEditable,
           field.placeholderString == placeholder {
            return field
        }
        for sub in view.subviews {
            if let hit = findField(in: sub, placeholder: placeholder) { return hit }
        }
        return nil
    }

    /// Wird gerade in einem Feld des Fensters geschrieben (Editor, Seitenname) – nicht in der Suche?
    private var editingText: Bool {
        guard let tv = panel?.firstResponder as? NSTextView else { return false }
        return (tv.delegate as AnyObject?) !== searchField
    }

    /// Steht der Cursor im Suchfeld?
    private var inSearch: Bool {
        guard let tv = panel?.firstResponder as? NSTextView else { return false }
        return (tv.delegate as AnyObject?) === searchField
    }

    func controlTextDidChange(_ obj: Notification) {
        model.query = searchField?.stringValue ?? ""
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self, let panel = self.panel, event.window === panel else { return event }
                self.doubleTap.reset()      // Strg + Taste im Fenster ist kein Tipp auf Strg
                return self.handleKey(event) ? nil : event
            }
        }
    }

    /// Bearbeiten-Befehle für Eingabefelder (normalerweise aus dem Menü „Bearbeiten“)
    static func editAction(for keyCode: UInt16, shift: Bool) -> Selector? {
        switch keyCode {
        case 9: return #selector(NSText.paste(_:))                 // ⌘V
        case 8: return #selector(NSText.copy(_:))                  // ⌘C
        case 7: return #selector(NSText.cut(_:))                   // ⌘X
        case 0: return #selector(NSText.selectAll(_:))             // ⌘A
        case 6: return shift ? Selector(("redo:")) : Selector(("undo:"))   // ⌘Z / ⇧⌘Z
        default: return nil
        }
    }

    /// Bearbeiten-Befehl ab dem Feld mit dem Cursor durch die Responder-Kette schicken
    /// (bis zum Fenster, das ⌘Z/⇧⌘Z kennt) – unabhängig davon, welches Fenster gerade aktiv ist
    private func performEdit(_ action: Selector) {
        if let responder = panel?.firstResponder, responder.tryToPerform(action, with: nil) { return }
        NSApp.sendAction(action, to: nil, from: nil)
    }

    private static let digitCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]   // 1 … 9, 0
    private static let keypadCodes: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]  // Ziffernblock 1 … 9, 0

    /// true = Taste verbraucht
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let option = flags.contains(.option)

        // Kürzel für eine App wird aufgenommen: jede Taste gehört der Aufnahme
        if model.recordingJumpID != nil {
            if event.keyCode == 53 { model.stopRecording() }
            else if let combo = HotKeyCombo(event: event) { model.record(combo) }
            else { NSSound.beep() }
            return true
        }
        // Beim Schreiben im Editor oder am Seitennamen gehören die Tasten dem Feld – nur esc nicht.
        // Nimble hat kein Bearbeiten-Menü, darum ⌘V, ⌘C, ⌘X, ⌘A, ⌘Z hier selbst weiterreichen.
        if editingText {
            if cmd, let action = Self.editAction(for: event.keyCode, shift: flags.contains(.shift)) {
                performEdit(action)
                return true
            }
            guard event.keyCode == 53 else { return false }
            if model.renamingPage { model.endRenaming() } else { model.closeEditor() }
            return true
        }
        // Im Suchfeld: ⌘V, ⌘C, ⌘X, ⌘A, ⌘Z wie in jedem Textfeld. ⌘⇧← / ⌘⇧→ markieren bis zum
        // Anfang/Ende (danach löscht ⌫), ⌘← / ⌘→ springen dorthin, sobald etwas im Feld steht.
        if cmd, inSearch {
            if let action = Self.editAction(for: event.keyCode, shift: flags.contains(.shift)) {
                performEdit(action)
                return true
            }
            if event.keyCode == 123 || event.keyCode == 124,
               flags.contains(.shift) || !(searchField?.stringValue.isEmpty ?? true) {
                return false
            }
            // ⌘⌫ mit Suchtext löscht Text im Feld, nie einen Eintrag
            if event.keyCode == 51, !(searchField?.stringValue.isEmpty ?? true) { return false }
        }
        // Bildvorschau: Leertaste öffnet/schließt (in der Spalte Bilder), esc schließt
        if model.previewID != nil, event.keyCode == 53 || event.keyCode == 49 {
            model.previewID = nil
            return true
        }
        if event.keyCode == 49, !cmd, model.column == .images, model.query.isEmpty {
            model.togglePreview()
            return true
        }
        if event.keyCode == 53, model.renamingPage || model.editingID != nil {
            if model.renamingPage { model.endRenaming() } else { model.closeEditor() }
            return true
        }
        // Seite der Pinnwand: Ziffernblock oder ⌥1 … ⌥9, ⌥0
        if !cmd, let slot = Self.keypadCodes.firstIndex(of: event.keyCode) {
            model.selectPage(slot); return true
        }
        if option, !cmd, let slot = Self.digitCodes.firstIndex(of: event.keyCode) {
            model.selectPage(slot); return true
        }
        if option, !cmd, event.keyCode == 126 { model.moveSelectedPinned(-1); return true }   // ⌥↑
        if option, !cmd, event.keyCode == 125 { model.moveSelectedPinned(1); return true }    // ⌥↓

        switch event.keyCode {
        case 125: model.move(1); return true                                  // ↓
        case 126: model.move(-1); return true                                 // ↑
        case 48:                                                              // Tab / ⇧Tab
            model.switchColumn(flags.contains(.shift) ? -1 : 1); return true
        case 123 where !cmd && model.query.isEmpty: model.switchColumn(-1); return true   // ←
        case 124 where !cmd && model.query.isEmpty: model.switchColumn(1); return true    // →
        case 121: model.move(8); return true                                  // Bild ab
        case 116: model.move(-8); return true                                 // Bild auf
        case 36, 76:                                                          // ↩
            if let item = model.selectedItem { activate(item) } else { NSSound.beep() }
            return true
        case 53:                                                              // esc
            if !model.query.isEmpty {
                searchField?.stringValue = ""
                model.query = ""
            } else {
                close(paste: nil)
            }
            return true
        default: break
        }
        guard cmd else { return false }
        if let slot = Self.digitCodes.firstIndex(of: event.keyCode) {
            if let item = model.pinnedItem(slot: slot) { activate(item) } else { NSSound.beep() }
            return true
        }
        switch event.keyCode {
        case 123: model.turnPage(-1); return true                             // ⌘←
        case 124: model.turnPage(1); return true                              // ⌘→
        case 35:                                                              // ⌘P
            if let item = model.selectedItem { model.togglePin(item) } else { NSSound.beep() }
            return true
        case 45:                                                              // ⌘N
            model.newSnippet()
            return true
        case 14:                                                              // ⌘E
            if let item = model.selectedItem, item.kind == .text { model.edit(item) } else { NSSound.beep() }
            return true
        case 51:                                                              // ⌘⌫ (leeres Suchfeld)
            if let item = model.selectedItem { confirmDelete(item) } else { NSSound.beep() }
            return true
        case 13:                                                              // ⌘W
            close(paste: nil)
            return true
        default:
            return false
        }
    }

    private func activate(_ item: ClipItem) {
        close(paste: item)
    }

    @objc private func panelResignedKey(_ note: Notification) {
        guard !suppressAutoClose else { return }
        // Einen Moment warten: Kontextmenüs und eigene Dialoge holen den Fokus nur kurz
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible, !panel.isKeyWindow,
                      !self.suppressAutoClose, NSApp.modalWindow == nil else { return }
                self.close(paste: nil, restoreFocus: false)
            }
        }
    }

    private func close(paste item: ClipItem?, restoreFocus: Bool = true) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if model.editingID != nil { model.closeEditor() }
        model.renamingPage = false
        model.hoveredID = nil
        model.previewID = nil
        model.stopRecording()
        guard panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        if restoreFocus, let prev = previousApp, NSWorkspace.shared.frontmostApplication != prev {
            prev.activate()
        }
        guard let item else { return }
        guard write(item) else { NSSound.beep(); return }
        store.bump(item.id)
        if cfg.pasteDirectly && AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                ClipboardController.postKey(9, flags: .maskCommand)    // ⌘V
            }
        }
    }

    /// false, wenn nichts geschrieben wurde (Video nicht mehr da) – dann auch nicht einfügen
    @discardableResult
    private func write(_ item: ClipItem) -> Bool {
        if item.kind == .video && !FileManager.default.fileExists(atPath: item.text) { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .video:
            // als Datei, wie im Finder kopiert – Mail, Chats und Finder fügen das Video ein
            pb.writeObjects([item.videoURL as NSURL])
        case .text:
            pb.setString(item.text, forType: .string)
        case .image:
            if let data = store.imageData(for: item) {
                pb.setData(data, forType: .png)
                if let rep = NSBitmapImageRep(data: data), let tiff = rep.tiffRepresentation {
                    pb.setData(tiff, forType: .tiff)
                }
            }
        }
        ignoreChangeCount = pb.changeCount
        lastChangeCount = pb.changeCount
        return true
    }

    nonisolated static func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    // MARK: Taste doppelt tippen

    /// true, wenn der Tastendruck ein Doppeltipp war (dann öffnet sich das Fenster)
    private func checkDoubleTap(_ event: NSEvent) -> Bool {
        guard let target = cfg.doubleTapKey,
              doubleTap.key(event.charactersIgnoringModifiers, keyCode: event.keyCode, flags: event.modifierFlags,
                            isRepeat: event.isARepeat, at: event.timestamp, target: target) else { return false }
        typed = ""
        // Die beiden getippten Buchstaben wieder löschen – nur in Textfeldern, sonst könnte ⌫ etwas anderes löschen
        if DoubleTapDetector.focusIsText() {
            ClipboardController.postKey(51)
            ClipboardController.postKey(51)
            // erst danach öffnen, damit ⌫ noch in der App ankommt und nicht im Suchfeld
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                MainActor.assumeIsolated { self?.toggle() }
            }
        } else {
            toggle()
        }
        return true
    }

    private func flagsChanged(_ event: NSEvent) {
        guard let target = cfg.doubleTapKey,
              doubleTap.flags(event.modifierFlags, at: event.timestamp, target: target) else { return }
        typed = ""
        toggle()
    }

    // MARK: #Kürzel in jeder App

    private func globalKeyDown(_ event: NSEvent) {
        if checkDoubleTap(event) { return }
        guard cfg.expandAbbreviations else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) {
            typed = ""
            return
        }
        switch event.keyCode {
        case 51:                                   // ⌫
            if !typed.isEmpty { typed.removeLast() }
            return
        case 123, 124, 125, 126, 36, 76, 48, 53:   // Pfeile, Return, Tab, Esc
            typed = ""
            return
        default: break
        }
        guard let chars = event.characters, !chars.isEmpty else { return }
        if chars == " " {
            // Kürzel, das Teil eines längeren ist, wird mit Leertaste ausgelöst
            if let item = match(in: typed, requireUnique: false) {
                expand(item, delete: item.abbreviation.count + 1)
            }
            typed = ""
            return
        }
        typed += chars.lowercased()
        if typed.count > 48 { typed = String(typed.suffix(48)) }
        if let item = match(in: typed, requireUnique: true) {
            expand(item, delete: item.abbreviation.count)
            typed = ""
        }
    }

    private func match(in buffer: String, requireUnique: Bool) -> ClipItem? {
        guard buffer.contains("#") else { return nil }
        let all = store.abbreviated
        // längstes passendes Kürzel gewinnt
        let hits = all.filter { buffer.hasSuffix($0.abbreviation) }
            .sorted { $0.abbreviation.count > $1.abbreviation.count }
        guard let hit = hits.first else { return nil }
        // Vor dem # darf kein Buchstabe stehen (sonst wäre es z. B. ein Hashtag mitten im Wort)
        let before = buffer.dropLast(hit.abbreviation.count).last
        if let before, before.isLetter || before.isNumber { return nil }
        if requireUnique {
            let longer = all.contains { $0.abbreviation != hit.abbreviation && $0.abbreviation.hasPrefix(hit.abbreviation) }
            if longer { return nil }
        }
        return hit
    }

    private func expand(_ item: ClipItem, delete count: Int) {
        guard AXIsProcessTrusted() else { return }
        let pb = NSPasteboard.general
        let previous = pb.string(forType: .string)
        // Getipptes Kürzel löschen …
        for _ in 0..<count { ClipboardController.postKey(51) }
        // … und den Text einfügen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                pb.clearContents()
                pb.setString(item.text, forType: .string)
                self.ignoreChangeCount = pb.changeCount
                self.lastChangeCount = pb.changeCount
                ClipboardController.postKey(9, flags: .maskCommand)
                // Danach die alte Zwischenablage zurücklegen
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let previous else { return }
                        pb.clearContents()
                        pb.setString(previous, forType: .string)
                        self.ignoreChangeCount = pb.changeCount
                        self.lastChangeCount = pb.changeCount
                    }
                }
            }
        }
    }
}
