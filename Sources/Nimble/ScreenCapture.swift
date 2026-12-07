import AppKit

// MARK: - Bildschirmfoto mit Nimble

/// Aufnahme per `screencapture -i` (Bereich wählen, Leertaste = Fenster, esc = abbrechen).
/// Braucht die Freigabe „Bildschirmaufnahme“ für Nimble.
@MainActor
enum ScreenCapture {
    private static var running = false

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Nimmt einen Bereich auf; `completion` bekommt das Bild (nil = abgebrochen).
    /// `freeze`: erst ein Standbild aller Bildschirme, die Auswahl geschieht darauf (`FrozenSelection`).
    /// Ohne Freigabe oder wenn das Standbild nicht klappt: Auswahl von macOS (`screencapture -i`).
    static func captureArea(freeze: Bool = false, completion: @escaping @MainActor (NSImage?) -> Void) {
        guard !running else { return }
        if !hasPermission { requestPermission() }
        running = true
        if freeze && hasPermission {
            FrozenSelection.start(completion: { image in
                running = false
                completion(image)
            }, fallback: {
                running = false
                captureArea(freeze: false, completion: completion)
            })
            return
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nimble-aufnahme-\(UUID().uuidString).png")
        Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-t", "png", file.path]
            do {
                try p.run()
                p.waitUntilExit()
            } catch {}
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            await MainActor.run {
                running = false
                completion(data.flatMap { NSImage(data: $0) })
            }
        }
    }
}

// MARK: - Bildschirmfotos von macOS übernehmen

/// Beobachtet den Ordner, in dem macOS Bildschirmfotos ablegt (Standard: Schreibtisch), und meldet neue.
/// Erkennt sie am Merkmal `kMDItemIsScreenCapture`, das macOS an jedes Bildschirmfoto hängt.
@MainActor
final class ScreenshotWatcher {
    var onScreenshot: ((URL) -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var folder: URL?
    private var known: Set<String> = []
    private var scanTask: Task<Void, Never>?
    private var startedAt = Date()

    var isRunning: Bool { source != nil }

    /// Ablageort laut macOS-Einstellung (Bildschirmfoto-App → Optionen → Sichern unter)
    static var screenshotFolder: URL {
        let fm = FileManager.default
        if let raw = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !raw.isEmpty {
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url }
        }
        return fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    func start(in override: URL? = nil) {
        let dir = override ?? Self.screenshotFolder
        if source != nil, folder == dir { return }
        stop()
        folder = dir
        startedAt = Date()
        known = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []))
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleScan() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel()
        source = nil
        scanTask?.cancel()
    }

    private func scheduleScan() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            // macOS schreibt die Datei erst fertig und setzt dann die Merkmale – kurz warten
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.scan()
        }
    }

    func scan() {
        guard let dir = folder else { return }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where !known.contains(name) {
            let url = dir.appendingPathComponent(name)
            guard !name.hasPrefix("."), Self.isScreenshot(url) else { continue }
            // Nur neue Dateien (nicht beim Umbenennen alter Bildschirmfotos)
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            known.insert(name)
            guard created >= startedAt.addingTimeInterval(-2) else { continue }
            onScreenshot?(url)
        }
        // Gelöschte vergessen, damit gleiche Namen später wieder zählen
        known = known.intersection(names)
    }

    nonisolated static func isScreenshot(_ url: URL) -> Bool {
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        return getxattr(url.path, attr, nil, 0, 0, 0) > 0
    }
}
