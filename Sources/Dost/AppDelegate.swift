import AppKit
import SwiftUI
import ServiceManagement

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

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.load()
        // Autostart beim ersten Start einmalig einschalten (in den Einstellungen abschaltbar)
        if !store.config.loginItemOffered {
            try? SMAppService.mainApp.register()
            store.config.loginItemOffered = true
        }
        controller.openSettings = { [weak self] in self?.openSettings() }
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let mods = store.config.modules

        if mods.clipboard {
            var title = "Zwischenablage öffnen"
            if let combo = store.config.clipboard.hotKey { title += "    \(combo.display)" }
            let clip = NSMenuItem(title: title, action: #selector(openClipboard(_:)), keyEquivalent: "")
            clip.target = self
            menu.addItem(clip)
            menu.addItem(.separator())
        }

        for dock in store.config.docks where mods.docks {
            var title = dock.mode == .popup ? "\(dock.name)  (Pop-up)" : dock.name
            if let combo = dock.hotKey { title += "    \(combo.display)" }
            let mi = NSMenuItem(title: title, action: #selector(toggleDockFromMenu(_:)), keyEquivalent: "")
            mi.representedObject = dock.id
            mi.target = self
            mi.state = controller.isShown(id: dock.id) ? .on : .off
            menu.addItem(mi)
        }
        if mods.docks && !store.config.docks.isEmpty {
            var title = "Alle Docks ein/aus"
            if let combo = store.config.toggleAllHotKey { title += "    \(combo.display)" }
            let all = NSMenuItem(title: title, action: #selector(toggleAll(_:)), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }

        if mods.docks {
            menu.addItem(.separator())
            let newDock = NSMenuItem(title: "Neues Dock", action: #selector(newDock(_:)), keyEquivalent: "")
            newDock.target = self
            menu.addItem(newDock)
        } else {
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(title: "Einstellungen …", action: #selector(openSettingsFromMenu(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let login = NSMenuItem(title: "Beim Anmelden starten", action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        if mods.system || mods.motion { menu.addItem(.separator()) }
        if mods.system {
            let tile = NSMenuItem(title: "Systemkachel", action: #selector(toggleTile(_:)), keyEquivalent: "")
            tile.target = self
            tile.state = store.config.stats.tileVisible ? .on : .off
            menu.addItem(tile)
            let consoleItem = NSMenuItem(title: "Systemkonsole …", action: #selector(openConsoleFromMenu(_:)), keyEquivalent: "")
            consoleItem.target = self
            menu.addItem(consoleItem)
        }
        if mods.motion {
            let trackerItem = NSMenuItem(title: "Bewegungs-Statistik …", action: #selector(openTrackerFromMenu(_:)), keyEquivalent: "")
            trackerItem.target = self
            menu.addItem(trackerItem)
        }
        if mods.system && !store.config.stats.menuBar {
            let stats = NSMenuItem(title: "Systemwerte in der Menüleiste", action: #selector(enableMenuStats(_:)), keyEquivalent: "")
            stats.target = self
            menu.addItem(stats)
        }
        let modules = NSMenuItem(title: "Module …", action: #selector(openWelcomeFromMenu(_:)), keyEquivalent: "")
        modules.target = self
        menu.addItem(modules)

        menu.addItem(.separator())
        let update = NSMenuItem(title: "Update installieren …", action: #selector(installUpdate(_:)), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        let version = NSMenuItem(title: Updater.versionLine, action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Dost beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleDockFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller.toggleDock(id: id)
    }

    @objc private func openClipboard(_ sender: NSMenuItem) {
        // Menü erst schließen lassen, dann öffnen
        DispatchQueue.main.async { [weak self] in self?.clipboard.open() }
    }

    @objc private func openWelcomeFromMenu(_ sender: NSMenuItem) {
        openWelcome()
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

    @objc private func enableMenuStats(_ sender: NSMenuItem) {
        store.config.stats.menuBar = true
    }

    @objc private func installUpdate(_ sender: NSMenuItem) {
        Updater.chooseAndInstall()
    }

    @objc private func toggleAll(_ sender: NSMenuItem) {
        controller.toggleAll()
    }

    @objc private func newDock(_ sender: NSMenuItem) {
        store.addNewDock()
        openSettings()
    }

    @objc private func openSettingsFromMenu(_ sender: NSMenuItem) {
        openSettings()
    }

    @objc private func toggleLoginItem(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Autostart ließ sich nicht ändern"
            alert.informativeText = "Lege Dost zuerst in den Ordner „Programme“ und versuche es dann erneut.\n\n\(error.localizedDescription)"
            alert.runModal()
        }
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
            let host = NSHostingController(rootView: WelcomeView(store: store) { [weak self] in
                guard let self else { return }
                self.welcomeWindow?.close()
                if self.store.isFirstLaunch && self.store.config.modules.docks { self.openSettings() }
            })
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

    func openSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(store: store, controller: controller))
            let window = NSWindow(contentViewController: host)
            window.title = "Dost – Einstellungen"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 780, height: 540))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
