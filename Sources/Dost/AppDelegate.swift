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
    private var trackerWindow: NSWindow?
    private var appearanceObservation: NSKeyValueObservation?
    private lazy var menuStats = MenuBarStats(store: store)
    private lazy var statsTile = StatsTileController(store: store)
    private lazy var motionTile = MotionTileController(store: store)
    private let console = ConsoleWindowController()
    private lazy var clipboard = ClipboardController(dockStore: store)
    private var welcomeWindow: NSWindow?
    private var editingWatch: Set<AnyCancellable> = []

    /// Erst nach dem SelfInstaller-Check true – vorher darf beim Beenden nichts gespeichert werden,
    /// sonst würden leere Standardwerte die echten Docks überschreiben.
    private var didStart = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard SelfInstaller.checkAtLaunch() else { return }
        didStart = true
        store.load()
        // Autostart beim ersten Start einmalig einschalten (in den Einstellungen abschaltbar).
        // Nur aus „Programme“ und im Hintergrund, damit der Start nie daran hängen bleibt.
        if !store.config.loginItemOffered && SelfInstaller.runsFromApplications {
            store.config.loginItemOffered = true
            DispatchQueue.global(qos: .utility).async {
                try? SMAppService.mainApp.register()
            }
        }
        controller.openSettings = { [weak self] in self?.openSettings(tab: .docks) }
        controller.afterSync = { [weak self] in self?.syncExtras() }
        AppActions.shared.openConsole = { [weak self] in self?.console.show() }
        AppActions.shared.openTracker = { [weak self] in self?.openTracker() }
        menuStats.onOpenConsole = { [weak self] in self?.console.show() }
        menuStats.onOpenTracker = { [weak self] in self?.openTracker() }
        setupStatusItem()
        controller.start()
        // Hell/Dunkel umgeschaltet → Docks und Kacheln neu aufbauen
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.controller.sync() }
        }
        if !store.config.welcomeShown { openWelcome() }
    }

    // MARK: Menüleiste

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "Dost")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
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

        if mods.docks {
            menu.addItem(.sectionHeader(title: "Docks"))
            for dock in store.config.docks {
                let title = dock.mode == .popup ? "\(dock.name) (an der Maus)" : dock.name
                let mi = item(title, #selector(toggleDockFromMenu(_:)), combo: dock.hotKey,
                              state: controller.isShown(id: dock.id))
                mi.representedObject = dock.id
            }
            if !store.config.docks.isEmpty {
                _ = item("Alle Docks ein/aus", #selector(toggleAll(_:)), combo: store.config.toggleAllHotKey)
            }
            _ = item("Neues Dock …", #selector(newDock(_:)))
        }
        if mods.clipboard {
            menu.addItem(.sectionHeader(title: "Zwischenablage"))
            _ = item("Zwischenablage öffnen", #selector(openClipboard(_:)), combo: store.config.clipboard.hotKey)
        }
        if mods.system {
            menu.addItem(.sectionHeader(title: "Systemwerte"))
            _ = item("In der Menüleiste", #selector(toggleMenuStats(_:)), state: store.config.stats.menuBar)
            _ = item("Systemkachel", #selector(toggleTile(_:)), state: store.config.stats.tileVisible)
            _ = item("Systemkonsole …", #selector(openConsoleFromMenu(_:)))
        }
        if mods.motion {
            menu.addItem(.sectionHeader(title: "Bewegung"))
            _ = item("Bewegungskachel", #selector(toggleMotionTile(_:)), state: store.config.tracker.tileVisible)
            _ = item("Bewegungs-Statistik …", #selector(openTrackerFromMenu(_:)))
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Einstellungen …", action: #selector(openSettingsFromMenu(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        _ = item("Update installieren …", #selector(installUpdate(_:)))
        let version = NSMenuItem(title: "Dost \(Updater.currentVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Dost beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Zeigt ein Dost-Kürzel rechts im Menü an (Buchstaben, Ziffern und F-Tasten; sonst als Text)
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

    @objc private func toggleDockFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller.toggleDock(id: id, temporary: false)
    }

    @objc private func openClipboard(_ sender: NSMenuItem) {
        // Menü erst schließen lassen, dann öffnen
        DispatchQueue.main.async { [weak self] in self?.clipboard.open() }
    }

    @objc private func toggleTile(_ sender: NSMenuItem) {
        store.config.stats.tileVisible.toggle()
    }

    @objc private func openConsoleFromMenu(_ sender: NSMenuItem) {
        console.show()
    }

    @objc private func openTrackerFromMenu(_ sender: NSMenuItem) {
        openTracker()
    }

    @objc private func toggleMenuStats(_ sender: NSMenuItem) {
        store.config.stats.menuBar.toggle()
    }

    @objc private func installUpdate(_ sender: NSMenuItem) {
        Updater.chooseAndInstall()
    }

    @objc private func toggleMotionTile(_ sender: NSMenuItem) {
        store.config.tracker.tileVisible.toggle()
    }

    @objc private func toggleAll(_ sender: NSMenuItem) {
        controller.toggleAll(temporary: false)
    }

    @objc private func newDock(_ sender: NSMenuItem) {
        SettingsSelection.shared.id = store.addNewDock()
        openSettings(tab: .docks)
    }

    @objc private func openSettingsFromMenu(_ sender: NSMenuItem) {
        openSettings()
    }

    // MARK: Systemwerte, Kachel, Zähler

    private func syncExtras() {
        menuStats.sync()
        statsTile.sync()
        motionTile.sync()
        clipboard.sync()
        InputTracker.shared.configure(enabled: store.config.modules.motion && store.config.tracker.enabled,
                                      countKeys: store.config.tracker.countKeys)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard didStart else { return }
        controller.hideTemporaryDocks()
        InputTracker.shared.saveIfNeeded()
        ClipboardStore.shared.save()
        store.save()
    }

    func openTracker() {
        if trackerWindow == nil {
            let host = NSHostingController(rootView: TrackerView(store: store))
            let window = NSWindow(contentViewController: host)
            window.title = "Dost – Bewegungs-Statistik"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 820, height: 560))
            window.isReleasedWhenClosed = false
            window.center()
            trackerWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        trackerWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Willkommen / Module

    func openWelcome() {
        store.config.welcomeShown = true
        if welcomeWindow == nil {
            let host = NSHostingController(rootView: WelcomeView(
                store: store,
                controller: controller,
                openDockSettings: { [weak self] in self?.openSettings(tab: .docks) },
                onDone: { [weak self] in self?.welcomeWindow?.close() }
            ))
            let window = NSWindow(contentViewController: host)
            window.title = "Dost"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            welcomeWindow = window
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
            window.title = "Dost – Einstellungen"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 780, height: 540))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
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
        sel.$id.combineLatest(sel.$tab)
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
