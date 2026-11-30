import AppKit
import SwiftUI

/// Sucht bei GitHub nach einer neuen Version (Releases des öffentlichen Repos).
/// Automatisch höchstens einmal am Tag (abschaltbar) oder auf Wunsch über das Menü.
/// Gesendet wird nur die übliche Anfrage an die öffentliche GitHub-Schnittstelle –
/// keine Daten über dich, deinen Mac oder deine Inhalte. Ohne Internet passiert einfach nichts.
/// Installiert wird nur, was die Nimble-Signatur trägt (Updater.install prüft das).
@MainActor
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()

    static let repo = "florianstangl/nimble"
    static let releasesPage = URL(string: "https://github.com/\(repo)/releases")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    private let defaults = UserDefaults.standard

    /// Automatisch nach Updates suchen (Standard: an)
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "updateCheckAuto") }
    }
    @Published private(set) var busy = false

    private var lastCheck: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: "updateLastCheck")) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: "updateLastCheck") }
    }
    private var skippedVersion: String? {
        get { defaults.string(forKey: "updateSkipVersion") }
        set { defaults.set(newValue, forKey: "updateSkipVersion") }
    }
    private var timer: Timer?

    private init() {
        automatic = UserDefaults.standard.object(forKey: "updateCheckAuto") as? Bool ?? true
    }

    struct Release {
        let version: String
        let dmg: URL
        let page: URL
    }

    // MARK: Ablauf

    /// Beim Start: kurz warten (Einrichtung, Netz), dann stündlich schauen, ob ein Tag vergangen ist
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in UpdateCheck.shared.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard automatic, Date().timeIntervalSince(lastCheck) > 20 * 3600 else { return }
        Task { await check(manual: false) }
    }

    /// „Nach Updates suchen …“ – meldet sich immer, auch wenn alles aktuell ist
    func checkNow() {
        Task { await check(manual: true) }
    }

    private func check(manual: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let release: Release?
        do {
            release = try await fetchLatest()
        } catch {
            if manual {
                info("Keine Verbindung zu GitHub",
                     "Nimble konnte nicht nachsehen, ob es eine neue Version gibt. Prüfe die Internetverbindung und versuch es später noch einmal.\n\n\(error.localizedDescription)",
                     warning: true)
            }
            return
        }
        lastCheck = Date()
        guard let release, Self.isNewer(release.version, than: Updater.currentVersion) else {
            if manual { info("Nimble ist aktuell", "Version \(Updater.currentVersion) ist die neueste.") }
            return
        }
        if !manual, release.version == skippedVersion { return }
        await offer(release)
    }

    private func offer(_ release: Release) async {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Nimble \(release.version) ist da"
        alert.informativeText = "Installiert ist Version \(Updater.currentVersion).\n\nNimble lädt die neue Version von GitHub, prüft die Signatur und startet neu. Deine Docks, Pins und Einstellungen bleiben erhalten."
        alert.addButton(withTitle: "Jetzt installieren")
        alert.addButton(withTitle: "Später")
        alert.addButton(withTitle: "Diese Version überspringen")
        let link = NSButton(title: "Was ist neu? (GitHub)", target: nil, action: nil)
        link.bezelStyle = .inline
        link.isBordered = false
        link.contentTintColor = .linkColor
        let page = release.page
        link.target = LinkTarget.shared
        link.action = #selector(LinkTarget.open(_:))
        LinkTarget.shared.url = page
        link.sizeToFit()
        alert.accessoryView = link
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            await download(release)
        case .alertThirdButtonReturn:
            skippedVersion = release.version
        default:
            break
        }
    }

    private func download(_ release: Release) async {
        let progress = ProgressWindow(text: "Nimble \(release.version) wird geladen …")
        let fm = FileManager.default
        do {
            let (temp, response) = try await URLSession.shared.download(from: release.dmg)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? fm.removeItem(at: temp)
                throw Updater.UpdateError.message("GitHub hat die Datei nicht geliefert.")
            }
            let file = fm.temporaryDirectory.appendingPathComponent("Nimble_v\(release.version)-\(UUID().uuidString).dmg")
            try fm.moveItem(at: temp, to: file)
            progress.close()
            // Prüft Signatur und Version, ersetzt die App und startet neu
            Updater.install(from: file, confirm: false)
            try? fm.removeItem(at: file)
        } catch {
            progress.close()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Download nicht möglich"
            alert.informativeText = "\(error.localizedDescription)\n\nDu kannst die DMG auch selbst laden und über Einstellungen → Allgemein → „Update aus Datei …“ installieren."
            alert.addButton(withTitle: "GitHub öffnen")
            alert.addButton(withTitle: "Schließen")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    // MARK: GitHub

    private struct APIRelease: Decodable {
        let tag_name: String
        let html_url: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    /// Neuestes veröffentlichtes Release (ohne Entwürfe und Vorabversionen); nil, wenn es noch keins gibt
    private func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: Self.latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Nimble/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else {
            throw Updater.UpdateError.message("GitHub antwortet nicht wie erwartet (Code \(status)).")
        }
        let api = try JSONDecoder().decode(APIRelease.self, from: data)
        let version = api.tag_name.hasPrefix("v") ? String(api.tag_name.dropFirst()) : api.tag_name
        // Am Release hängen Nimble_v<Version>.dmg und dieselbe Datei als Nimble.dmg (Direkt-Link) –
        // bevorzugt die mit Versionsnummer, sonst irgendeine DMG
        let dmgs = api.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        guard let asset = dmgs.first(where: { $0.name == "Nimble_v\(version).dmg" }) ?? dmgs.first,
              let dmg = URL(string: asset.browser_download_url), dmg.scheme == "https",
              let page = URL(string: api.html_url) else { return nil }
        return Release(version: version, dmg: dmg, page: page)
    }

    /// Vergleicht Versionen Stelle für Stelle: 1.10 > 1.9 > 1.0
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func info(_ title: String, _ text: String, warning: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if warning { alert.alertStyle = .warning }
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// Ziel für den Link im Hinweisfenster
@MainActor
private final class LinkTarget: NSObject {
    static let shared = LinkTarget()
    var url: URL?
    @objc func open(_ sender: Any?) {
        if let url { NSWorkspace.shared.open(url) }
    }
}

/// Kleines Fenster „wird geladen …“ während des Downloads
@MainActor
private final class ProgressWindow {
    private let panel: NSPanel

    init(text: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 70),
                        styleMask: [.titled, .hudWindow, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Nimble"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: text)
        let stack = NSStackView(views: [spinner, label])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        panel.contentView = stack
        panel.center()
        panel.orderFrontRegardless()
    }

    func close() { panel.close() }
}

/// Abschnitt „Updates“ im Reiter Allgemein
struct UpdateSettingsSection: View {
    @ObservedObject private var check = UpdateCheck.shared

    var body: some View {
        Section {
            Toggle("Automatisch nach Updates suchen", isOn: $check.automatic)
            HStack {
                Button(check.busy ? "Suche …" : "Jetzt nach Updates suchen") { check.checkNow() }
                    .disabled(check.busy)
                Button("Update aus Datei …") { Updater.chooseAndInstall() }
                Spacer()
                Link("Alle Versionen", destination: UpdateCheck.releasesPage)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Nimble fragt höchstens einmal am Tag bei GitHub nach, ob es eine neue Version gibt – ohne Daten über dich oder deinen Mac. Installiert wird nur, was die Nimble-Signatur trägt.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
