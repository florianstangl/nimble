import Foundation

@MainActor
final class DockStore: ObservableObject {
    static let shared = DockStore()

    @Published var config = AppConfig() {
        didSet {
            scheduleSave()
            onChange?()
        }
    }

    /// Wird bei jeder Änderung aufgerufen (der DockController hängt sich hier ein)
    var onChange: (@MainActor () -> Void)?
    private(set) var isFirstLaunch = false
    /// Nur für Vorschau-/Testprogramme: false = nie auf die Platte schreiben
    var savingEnabled = true
    private var saveTask: Task<Void, Never>?

    var fileURL: URL { AppPaths.file("docks.json") }

    func load() {
        if let data = try? Data(contentsOf: fileURL),
           var cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
            if cfg.version < 2 { migrateToV2(&cfg) }
            if cfg.version < 3 { migrateToV3(&cfg) }
            // 1.8: Docks sind standardmäßig gesperrt – Ziehen bewegt das Dock, Umordnen per „Symbole anordnen“
            if cfg.version < 4 { cfg.docksLocked = true; cfg.version = 4 }
            config = cfg
        } else {
            isFirstLaunch = true
            config = Self.freshConfig()
        }
        save()
    }

    /// Erster Start: keine Docks – die legt man selbst an oder lässt das macOS-Dock aufteilen
    static func freshConfig() -> AppConfig {
        AppConfig()
    }

    /// Nächstes freies Kürzel ⌃⌥1 … ⌃⌥9
    func nextFreeHotKey(excluding extra: [HotKeyCombo] = []) -> HotKeyCombo? {
        let used = config.docks.compactMap { $0.hotKey } + extra
        return (1...9).lazy.compactMap { HotKeyCombo.controlOptionDigit($0) }.first { !used.contains($0) }
    }

    /// v0.2 → v0.3: Design des ersten Docks wird zum globalen Design, alle Docks nutzen es
    private func migrateToV3(_ cfg: inout AppConfig) {
        if let first = cfg.docks.first { cfg.globalStyle = first.style }
        for i in cfg.docks.indices { cfg.docks[i].useGlobalStyle = true }
        cfg.version = 3
    }

    /// Design, das ein Dock gerade tatsächlich verwendet
    func effectiveStyle(for dock: DockConfig) -> DockStyle {
        dock.useGlobalStyle ? config.globalStyle : dock.style
    }

    /// Überträgt das Design eines Docks auf alle Docks
    func applyStyleToAll(from id: UUID) {
        guard let i = index(of: id) else { return }
        var cfg = config
        cfg.globalStyle = effectiveStyle(for: cfg.docks[i])
        for j in cfg.docks.indices { cfg.docks[j].useGlobalStyle = true }
        config = cfg
    }

    /// v0.1 → v0.2: Kürzel ⌃⌥1–9 übernehmen und den neuen Look setzen
    private func migrateToV2(_ cfg: inout AppConfig) {
        for i in cfg.docks.indices {
            cfg.docks[i].hotKey = HotKeyCombo.controlOptionDigit(i + 1)
            cfg.docks[i].style.background = .liquidGlass
            cfg.docks[i].style.shadow = false
            cfg.docks[i].style.border = false
            cfg.docks[i].style.padding = 6
            cfg.docks[i].style.spacing = 6
            cfg.docks[i].style.iconZoom = 1.15
        }
        cfg.toggleAllHotKey = HotKeyCombo.toggleAllDefault
        cfg.version = 2
    }

    func save() {
        guard savingEnabled else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            self?.save()
        }
    }

    func index(of id: UUID) -> Int? {
        config.docks.firstIndex { $0.id == id }
    }

    /// Neues Dock mit dem nächsten freien Kürzel ⌃⌥1–9
    @discardableResult
    func addNewDock() -> UUID {
        var dock = DockConfig(name: "Neues Dock")
        let used = config.docks.compactMap { $0.hotKey }
        for n in 1...9 {
            if let combo = HotKeyCombo.controlOptionDigit(n), !used.contains(combo) {
                dock.hotKey = combo
                break
            }
        }
        config.docks.append(dock)
        return dock.id
    }
}
