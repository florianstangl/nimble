import AppKit
import SwiftUI
import ServiceManagement
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = DockStore.shared
    private lazy var controller = DockController(store: store)
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var appearanceObservation: NSKeyValueObservation?
    private lazy var menuStats = MenuBarStats(store: store)
    private lazy var clipboard = ClipboardController(dockStore: store)
    private lazy var shelf: FileShelf = {
        let shelf = FileShelf(store: store)
        shelf.menuBarAnchor = { [weak self] in self?.statusItem?.button?.window?.frame }   // ohne eigenes Ablage-Symbol
        shelf.onIndicator = { [weak self] count in self?.showShelfDot(count) }
        return shelf
    }()
    private var welcomeWindow: NSWindow?
    private var editingWatch: Set<AnyCancellable> = []

    /// Erst nach dem SelfInstaller-Check true – vorher darf beim Beenden nichts gespeichert werden,
    /// sonst würden leere Standardwerte die echten Docks überschreiben.
    private var didStart = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard SelfInstaller.checkAtLaunch() else { return }
        didStart = true
        Migration.prepare()
        store.load()
        // Autostart beim ersten Start einmalig einschalten (in den Einstellungen abschaltbar).
        // Nur aus „Programme“ und im Hintergrund, damit der Start nie daran hängen bleibt.
        // (auch beim ersten Start von Nimble nach Dost – der Autostart gehört zur jeweiligen App)
        if (!store.config.loginItemOffered || !store.config.setupDone) && SelfInstaller.runsFromApplications {
            store.config.loginItemOffered = true
            DispatchQueue.global(qos: .utility).async {
                try? SMAppService.mainApp.register()
            }
        }
        controller.openSettings = { [weak self] in self?.openSettings(tab: .docks) }
        controller.openMacros = { [weak self] in self?.openSettings(tab: .macros) }
        controller.afterSync = { [weak self] in self?.syncExtras() }
        clipboard.openSettings = { [weak self] in self?.openSettings(tab: .clipboard) }
        Guide.handler = { [weak self] section in
            SettingsSelection.shared.guideSection = section
            self?.openSettings(tab: .guide)
        }
        clipboard.putFilesInShelf = { [weak self] urls in
            guard let self, self.store.config.modules.shelf else { NSSound.beep(); return }
            self.shelf.show(byShake: false)
            self.shelf.add(urls)
        }
        setupStatusItem()
        controller.start()
        // Hell/Dunkel umgeschaltet → Docks und Kacheln neu aufbauen
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.controller.sync() }
        }
        if !store.config.setupDone { openWelcome() }
        UpdateCheck.shared.start()
        CrashReport.offerAtLaunch()
    }

    // MARK: Menüleiste

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NimbleMark.menuBarImage()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// Liegen Dateien in der Ablage, wird der große Punkt des Nimble-Zeichens orange.
    /// Eigene Ebene über dem Zeichen, damit das Zeichen selbst einfarbig bleibt (passt sich hell/dunkel an).
    private func showShelfDot(_ count: Int) {
        guard let button = statusItem?.button else { return }
        let id = NSUserInterfaceItemIdentifier("shelfDot")
        let dot = button.subviews.first { $0.identifier == id } ?? {
            let v = NSView()
            v.identifier = id
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.systemOrange.cgColor
            button.addSubview(v)
            return v
        }()
        // Lage aus dem Zeichen berechnen (das Bild steht mittig im Knopf)
        let big = NimbleMark.bigDot
        let r = big.radius + 0.6
        let b = button.bounds, img = NimbleMark.size
        let x = (b.width - img.width) / 2 + big.center.x
        let yUp = (b.height - img.height) / 2 + big.center.y
        let y = button.isFlipped ? b.height - yUp : yUp
        dot.frame = NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
        dot.layer?.cornerRadius = r
        dot.isHidden = count == 0
        button.toolTip = count > 0 ? "Nimble · \(count) \(count == 1 ? "Datei" : "Dateien") in der Ablage" : "Nimble"
    }

    /// Menü nach Modulen gegliedert; Tastenkürzel stehen rechts wie in jedem macOS-Menü.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let mods = store.config.modules

        func item(_ title: String, _ action: Selector, combo: HotKeyCombo? = nil, state: Bool? = nil) -> NSMenuItem {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
            mi.target = self
            if let combo { Self.applyShortcut(combo, to: mi) }
            if let state { mi.state = state ? .on : .off }
            menu.addItem(mi)
            return mi
        }

        // Einstellungen ganz oben; die einzelnen Docks stehen bewusst nicht im Menü
        // (jedes Dock hat sein eigenes Rechtsklick-Menü), sonst wird es mit vielen Docks unübersichtlich.
        let settings = NSMenuItem(title: "Einstellungen …", action: #selector(openSettingsFromMenu(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        if mods.docks {
            menu.addItem(.sectionHeader(title: "Docks"))
            if !store.config.docks.isEmpty {
                _ = item("Alle Docks ein/aus", #selector(toggleAll(_:)), combo: store.config.toggleAllHotKey)
            }
            if store.config.docks.contains(where: { $0.mode == .pinned }) {
                let front = controller.anyPinnedDockInFront
                let level = item(front ? "Alle Docks in den Hintergrund" : "Alle Docks in den Vordergrund", #selector(toggleAllLevels(_:)))
                level.image = NSImage(systemSymbolName: front ? "square.3.layers.3d.bottom.filled" : "square.3.layers.3d.top.filled",
                                      accessibilityDescription: nil)
            }
            if !store.config.docks.isEmpty {
                let lock = item(controller.lockTitle, #selector(toggleDockLock(_:)))
                lock.image = NSImage(systemSymbolName: controller.lockSymbol, accessibilityDescription: nil)
            }
            // Bildschirm-Profile: je Aufbau (Laptop allein, am Schreibtisch …) eine eigene Anordnung
            let layouts = controller.savedLayouts
            if store.config.layoutPerScreen && layouts.count > 1 {
                let sub = NSMenu()
                for l in layouts {
                    let mi = NSMenuItem(title: l.name, action: l.current ? nil : #selector(applyLayout(_:)), keyEquivalent: "")
                    mi.target = self
                    mi.representedObject = l.key
                    mi.state = l.current ? .on : .off
                    sub.addItem(mi)
                }
                sub.addItem(.separator())
                let note = NSMenuItem(title: "Wechselt beim An- und Abstecken von selbst", action: nil, keyEquivalent: "")
                note.isEnabled = false
                sub.addItem(note)
                let parent = NSMenuItem(title: "Bildschirm-Profil", action: nil, keyEquivalent: "")
                parent.submenu = sub
                menu.addItem(parent)
                parent.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
            }
            _ = item("Neues Dock …", #selector(newDock(_:)))
        }
        if mods.clipboard {
            menu.addItem(.sectionHeader(title: "Zwischenablage"))
            _ = item("Zwischenablage öffnen", #selector(openClipboard(_:)), combo: store.config.clipboard.hotKey)
            _ = item("Bildschirmfoto aufnehmen", #selector(takeScreenshot(_:)), combo: store.config.clipboard.screenshot.hotKey)
        }
        if mods.shelf {
            menu.addItem(.sectionHeader(title: "Ablage"))
            let count = shelf.urls.count
            _ = item(count > 0 ? "Ablage für Dateien (\(count))" : "Ablage für Dateien", #selector(toggleShelf(_:)),
                     combo: store.config.clipboard.shelf.hotKey, state: shelf.isVisible)
        }
        if mods.recorder && ScreenRecorder.isSupported {
            menu.addItem(.sectionHeader(title: "Bildschirmaufnahme"))
            let rec = ScreenRecorder.shared
            _ = item(rec.isRecording ? "Aufnahme beenden und sichern" : "Bildschirm aufnehmen …",
                     #selector(toggleRecording(_:)), combo: store.config.recorder.hotKey)
            if rec.isRecording {
                _ = item(rec.isPaused ? "Aufnahme fortsetzen" : "Aufnahme pausieren", #selector(pauseRecording(_:)))
            }
            _ = item("Aufnahme bearbeiten …", #selector(editRecording(_:)))
        }
        if mods.system {
            menu.addItem(.sectionHeader(title: "Systemwerte"))
            _ = item("In der Menüleiste", #selector(toggleMenuStats(_:)), state: store.config.stats.menuBar)
        }

        if mods.macros && !store.config.macros.isEmpty {
            menu.addItem(.sectionHeader(title: "Makros"))
            for macro in store.config.macros {
                let mi = item(macro.displayName, #selector(runMacro(_:)), combo: macro.hotKey)
                mi.representedObject = macro.id
            }
        }

        menu.addItem(.separator())
        menu.addItem(Guide.menuItem())
        _ = item("Nach Updates suchen …", #selector(installUpdate(_:)))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Nimble beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Zeigt ein Nimble-Kürzel rechts im Menü an (Buchstaben, Ziffern und F-Tasten; sonst als Text)
    private static func applyShortcut(_ combo: HotKeyCombo, to item: NSMenuItem) {
        var flags: NSEvent.ModifierFlags = []
        if combo.modifiers & HotKeyLabels.control != 0 { flags.insert(.control) }
        if combo.modifiers & HotKeyLabels.option != 0 { flags.insert(.option) }
        if combo.modifiers & HotKeyLabels.shift != 0 { flags.insert(.shift) }
        if combo.modifiers & HotKeyLabels.command != 0 { flags.insert(.command) }
        var key: String?
        if combo.keyLabel.count == 1, let ch = combo.keyLabel.lowercased().first, ch.isLetter || ch.isNumber {
            key = String(ch)
        } else if combo.keyLabel.hasPrefix("F"), let n = Int(combo.keyLabel.dropFirst()), (1...20).contains(n),
                  let scalar = UnicodeScalar(NSF1FunctionKey + n - 1) {
            key = String(Character(scalar))
        }
        if let key {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = flags
        } else {
            item.title += "    \(combo.display)"
        }
    }

    @objc private func openClipboard(_ sender: NSMenuItem) {
        // Menü erst schließen lassen, dann öffnen
        DispatchQueue.main.async { [weak self] in self?.clipboard.open() }
    }

    @objc private func takeScreenshot(_ sender: NSMenuItem) {
        // Menü erst schließen lassen, sonst ist es mit auf dem Bild
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.clipboard.takeScreenshot() }
    }

    @objc private func toggleRecording(_ sender: NSMenuItem) {
        // Menü erst schließen lassen, sonst liegt es über der Auswahl
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ScreenRecorder.shared.toggle() }
    }

    @objc private func runMacro(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        // Menü erst schließen lassen, damit die App dahinter wieder die Tasten bekommt
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MacroController.shared.start(id) }
    }

    @objc private func pauseRecording(_ sender: NSMenuItem) {
        ScreenRecorder.shared.togglePause()
    }

    @objc private func editRecording(_ sender: NSMenuItem) {
        DispatchQueue.main.async { VideoEditorWindow.chooseAndOpen() }
    }

    @objc private func toggleShelf(_ sender: NSMenuItem) {
        DispatchQueue.main.async { [weak self] in self?.shelf.toggle() }
    }

    func showShelf() { shelf.show(byShake: false) }

    @objc private func toggleMenuStats(_ sender: NSMenuItem) {
        store.config.stats.menuBar.toggle()
    }

    @objc private func installUpdate(_ sender: NSMenuItem) {
        UpdateCheck.shared.checkNow()
    }

    @objc private func toggleAll(_ sender: NSMenuItem) {
        controller.toggleAll(temporary: false)
    }

    @objc private func toggleAllLevels(_ sender: NSMenuItem) {
        controller.setAllPinnedLevels(controller.anyPinnedDockInFront ? .desktop : .front)
    }

    @objc private func toggleDockLock(_ sender: NSMenuItem) {
        controller.toggleLock(sender)
    }

    @objc private func applyLayout(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        controller.applyLayout(key: key)
    }

    @objc private func newDock(_ sender: NSMenuItem) {
        SettingsSelection.shared.id = store.addNewDock()
        openSettings(tab: .docks)
    }

    @objc private func openSettingsFromMenu(_ sender: NSMenuItem) {
        openSettings()
    }

    // MARK: Systemwerte in der Menüleiste, Zwischenablage

    private func syncExtras() {
        menuStats.sync()
        clipboard.sync()
        shelf.sync()
        ScreenRecorder.shared.sync()
        MicMenu.shared.sync(enabled: store.config.modules.mic, hotKey: store.config.micHotKey)
        MacroController.shared.sync(store.config)
        FinderCut.shared.update(enabled: store.config.modules.shelf && store.config.clipboard.finderCut)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard didStart else { return }
        controller.hideTemporaryDocks()
        ClipboardStore.shared.save()
        store.save()
    }

    // MARK: Willkommen / Module

    func openWelcome() {
        if welcomeWindow == nil {
            let host = NSHostingController(rootView: SetupView(
                store: store,
                controller: controller,
                openDockSettings: { [weak self] in self?.openSettings(tab: .docks) },
                onDone: { [weak self] in self?.welcomeWindow?.close() },
                clips: ClipboardStore.shared
            ))
            let window = NSWindow(contentViewController: host)
            window.title = "Nimble"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            welcomeWindow = window
            // Schließen per ✕ gilt als „Überspringen“; beim nächsten Öffnen beginnt die Einrichtung von vorn
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.store.config.setupDone = true
                    self?.welcomeWindow = nil
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Einstellungsfenster

    func openSettings(tab: SettingsSelection.Tab? = nil) {
        if let tab { SettingsSelection.shared.tab = tab }
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(store: store, controller: controller))
            let window = NSWindow(contentViewController: host)
            window.title = "Nimble – Einstellungen"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 780, height: 540))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
            EditKeys.install(for: window)
            watchEditedDock(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        updateEditedDock()
    }

    /// Das in den Einstellungen gewählte Dock bleibt aufgeklappt, solange das Fenster offen ist
    private func watchEditedDock(_ window: NSWindow) {
        let sel = SettingsSelection.shared
        // @Published meldet vor der Änderung – darum einen Durchlauf später lesen
        sel.$id.combineLatest(sel.tabState.$tab)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateEditedDock() }
            .store(in: &editingWatch)
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.updateEditedDock() }
                .store(in: &editingWatch)
        }
    }

    private func updateEditedDock() {
        let sel = SettingsSelection.shared
        let open = settingsWindow.map { $0.isVisible && !$0.isMiniaturized } ?? false
        guard open, sel.tab == .docks else { controller.editingDockID = nil; return }
        // „Alle Docks“ (gemeinsames Design): das zuletzt gewählte Dock bleibt als Vorschau offen
        if sel.id == SettingsSelection.allDocks { return }
        controller.editingDockID = sel.id
    }
}
