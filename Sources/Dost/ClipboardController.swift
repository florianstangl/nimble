import AppKit
import SwiftUI

/// Modul „Zwischenablage“: Verlauf, angeheftete Einträge, #Kürzel und das Suchfenster.
@MainActor
final class ClipboardController: NSObject, NSSearchFieldDelegate {
    private let dockStore: DockStore
    let store = ClipboardStore.shared
    private lazy var model = ClipPanelModel(store: store)

    private var enabled = false
    private var pollTimer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var ignoreChangeCount: Int?

    private var panel: ClipboardPanel?
    private var searchField: NSSearchField?
    private var keyMonitor: Any?
    private var previousApp: NSRunningApplication?

    // STRG-Antippen und Kürzel-Erweiterung
    private var globalKeyMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalMouseMonitor: Any?
    private var ctrlDownAt: Date?
    private var ctrlDirty = false
    private var typed = ""
    private var hotKeySignature = ""

    private var cfg: ClipboardConfig { dockStore.config.clipboard }

    init(dockStore: DockStore) {
        self.dockStore = dockStore
        super.init()
    }

    // MARK: Ein/aus

    func sync() {
        let shouldRun = dockStore.config.modules.clipboard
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
        updateMonitors()
    }

    private func updateHotKey() {
        let combo = enabled ? cfg.hotKey : nil
        let sig = combo.map { "\($0.keyCode)-\($0.modifiers)" } ?? "none"
        guard sig != hotKeySignature else { return }
        hotKeySignature = sig
        if let combo {
            HotKeyManager.shared.set(group: "clipboard", bindings: [
                .init(keyCode: combo.keyCode, modifiers: combo.modifiers) { [weak self] in self?.toggle() }
            ])
        } else {
            HotKeyManager.shared.clear(group: "clipboard")
        }
    }

    private func updateMonitors() {
        let wantKeys = enabled && (cfg.controlTap || cfg.expandAbbreviations)
        let wantFlags = enabled && cfg.controlTap

        if wantKeys, globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.globalKeyDown(event) }
            }
        } else if !wantKeys, let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
            typed = ""
        }

        if wantFlags, globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.flagsChanged(event) }
            }
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.flagsChanged(event) }
                return event
            }
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] _ in
                MainActor.assumeIsolated { self?.ctrlDirty = true }
            }
        } else if !wantFlags {
            for m in [globalFlagsMonitor, localFlagsMonitor, globalMouseMonitor].compactMap({ $0 }) {
                NSEvent.removeMonitor(m)
            }
            globalFlagsMonitor = nil
            localFlagsMonitor = nil
            globalMouseMonitor = nil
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
        guard enabled else { return }
        store.loadIfNeeded()
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { previousApp = front }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        model.query = ""
        searchField?.stringValue = ""
        purgeOld()
        model.accessibilityMissing = cfg.pasteDirectly && !AXIsProcessTrusted()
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
        field.font = .systemFont(ofSize: 17)
        field.focusRingType = .none
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.delegate = self
        field.autoresizingMask = [.width, .minYMargin]
        field.sendsSearchStringImmediately = true
        searchField = field

        let list = ClipHostingView(rootView: ClipListView(model: model, store: store) { [weak self] item in
            self?.activate(item)
        })
        model.onFocusField = { [weak self] placeholder in self?.focusField(placeholder: placeholder) }
        model.onFocusSearch = { [weak self] in
            guard let self, let field = self.searchField else { return }
            self.panel?.makeFirstResponder(field)
        }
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

    func controlTextDidChange(_ obj: Notification) {
        model.query = searchField?.stringValue ?? ""
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self, let panel = self.panel, event.window === panel else { return event }
                self.ctrlDirty = true
                return self.handleKey(event) ? nil : event
            }
        }
    }

    private static let digitCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]   // 1 … 9, 0
    private static let keypadCodes: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]  // Ziffernblock 1 … 9, 0

    /// true = Taste verbraucht
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let option = flags.contains(.option)

        // Beim Schreiben im Editor oder am Seitennamen gehören die Tasten dem Feld – nur esc nicht
        if editingText {
            guard event.keyCode == 53 else { return false }
            if model.renamingPage { model.endRenaming() } else { model.closeEditor() }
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
        case 51:                                                              // ⌘⌫
            if let item = model.selectedItem {
                if model.editingID == item.id { model.deleteEditing() } else { store.delete(item.id); model.rebuild() }
            }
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

    private func close(paste item: ClipItem?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if model.editingID != nil { model.closeEditor() }
        model.renamingPage = false
        model.hoveredID = nil
        guard panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        if let prev = previousApp, NSWorkspace.shared.frontmostApplication != prev {
            prev.activate()
        }
        guard let item else { return }
        write(item)
        store.bump(item.id)
        if cfg.pasteDirectly && AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                ClipboardController.postKey(9, flags: .maskCommand)    // ⌘V
            }
        }
    }

    private func write(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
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

    // MARK: STRG antippen

    private func flagsChanged(_ event: NSEvent) {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if f == .control {
            ctrlDownAt = Date()
            ctrlDirty = false
        } else if f.isEmpty {
            if let t = ctrlDownAt, !ctrlDirty, Date().timeIntervalSince(t) < 0.35 {
                toggle()
            }
            ctrlDownAt = nil
        } else {
            ctrlDownAt = nil
        }
    }

    // MARK: #Kürzel in jeder App

    private func globalKeyDown(_ event: NSEvent) {
        ctrlDirty = true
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
