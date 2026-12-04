import AppKit
import AVFoundation
import CryptoKit
import ImageIO

// MARK: - Daten

extension Notification.Name {
    /// Eine Aufnahme wurde gesichert oder ein Video exportiert (object: URL der Datei)
    static let nimbleVideoSaved = Notification.Name("NimbleVideoSaved")
}

enum ClipKind: String, Codable {
    case text, image
    /// Aufnahme aus Nimble: `text` = Pfad der Videodatei, `imageFile` = Vorschaubild
    case video
}

/// Ein Eintrag der Zwischenablage. Angeheftete Einträge sind zugleich die Textbausteine
/// (mit optionalem Titel und #Kürzel).
struct ClipItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: ClipKind = .text
    var text: String = ""
    var imageFile: String?          // Dateiname in Application Support/Nimble/clips
    var imageHash: String?
    var imageSize: String?          // z. B. „1280 × 720“
    var videoDuration: Double?      // Sekunden (nur Videos)
    var date = Date()
    var sourceApp: String?
    var title: String = ""
    var abbreviation: String = ""   // immer mit führendem #, oder leer
    /// Seite der Pinnwand (0 …), nur für angeheftete Einträge. -1 = noch keiner Seite zugeordnet
    var page: Int = 0

    enum CodingKeys: String, CodingKey {
        case id, kind, text, imageFile, imageHash, imageSize, videoDuration, date, sourceApp, title, abbreviation, page
    }

    init(kind: ClipKind = .text, text: String = "") {
        self.kind = kind
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(ClipKind.self, forKey: .kind) ?? .text
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        imageFile = try c.decodeIfPresent(String.self, forKey: .imageFile)
        imageHash = try c.decodeIfPresent(String.self, forKey: .imageHash)
        imageSize = try c.decodeIfPresent(String.self, forKey: .imageSize)
        videoDuration = try c.decodeIfPresent(Double.self, forKey: .videoDuration)
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        sourceApp = try c.decodeIfPresent(String.self, forKey: .sourceApp)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        abbreviation = try c.decodeIfPresent(String.self, forKey: .abbreviation) ?? ""
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? -1
    }

    /// Einzeilige Vorschau für Listen
    var preview: String {
        if kind == .image { return "Bild" + (imageSize.map { "  \($0)" } ?? "") }
        if kind == .video { return "Video  " + videoURL.deletingPathExtension().lastPathComponent }
        if !title.isEmpty { return title }
        let collapsed = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ⏎ ")
        return String(collapsed.prefix(160))
    }

    /// Bilder und Videos zeigen ein Vorschaubild
    var hasPicture: Bool { kind == .image || kind == .video }
    var videoURL: URL { URL(fileURLWithPath: text) }
    /// „0:42“ bzw. „1:02:03“
    var durationText: String? {
        guard let d = videoDuration, d.isFinite else { return nil }
        let t = Int(d.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// Kürzel immer klein und mit # vorne
    static func normalizeAbbreviation(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        if trimmed.isEmpty || trimmed == "#" { return "" }
        return trimmed.hasPrefix("#") ? trimmed : "#" + trimmed
    }
}

private struct ClipboardFile: Codable {
    var pinned: [ClipItem] = []
    var history: [ClipItem] = []
    var pageNames: [String] = []

    init(pinned: [ClipItem], history: [ClipItem], pageNames: [String]) {
        self.pinned = pinned
        self.history = history
        self.pageNames = pageNames
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pinned = try c.decodeIfPresent([ClipItem].self, forKey: .pinned) ?? []
        history = try c.decodeIfPresent([ClipItem].self, forKey: .history) ?? []
        pageNames = try c.decodeIfPresent([String].self, forKey: .pageNames) ?? []
    }
}

// MARK: - Speicher

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    @Published var pinned: [ClipItem] = [] { didSet { scheduleSave() } }
    @Published var history: [ClipItem] = [] { didSet { scheduleSave() } }
    /// Eigene Namen der Pinnwand-Seiten (leer = „Seite n“)
    @Published var pageNames: [String] = [] { didSet { scheduleSave() } }

    var historyLimit = 200
    /// Anzahl der Pinnwand-Seiten (aus den Einstellungen: 5 oder 10)
    var pageCount = 5
    /// Plätze pro Seite: ⌘1 … ⌘9, ⌘0
    static let slotsPerPage = 10
    private var loaded = false
    private var saveTask: Task<Void, Never>?
    private var imageCache: [String: NSImage] = [:]
    private var thumbCache: [String: NSImage] = [:]

    /// Für Prüfprogramme: eigener Ordner statt „Application Support/Nimble“
    private let folder: URL?
    private var fileURL: URL { folder?.appendingPathComponent("clipboard.json") ?? AppPaths.file("clipboard.json") }
    private var clipsFolder: URL { folder ?? AppPaths.clips }

    init(folder: URL? = nil) {
        self.folder = folder
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else {
            pinned = ClipboardStore.starterSnippets()
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(ClipboardFile.self, from: data) {
            var items = file.pinned
            // Ältere Fassungen kannten keine Seiten: der Reihe nach je 10 pro Seite verteilen
            if items.contains(where: { $0.page < 0 }) {
                var counts: [Int: Int] = [:]
                for item in items where item.page >= 0 { counts[item.page, default: 0] += 1 }
                var p = 0
                for i in items.indices where items[i].page < 0 {
                    while counts[p, default: 0] >= Self.slotsPerPage && p < 9 { p += 1 }
                    items[i].page = p
                    counts[p, default: 0] += 1
                }
            }
            pinned = items
            history = file.history
            pageNames = file.pageNames
        }
    }

    private static func starterSnippets() -> [ClipItem] {
        // Name aus dem Benutzerkonto des Macs, nichts fest Eingebautes
        let name = NSFullUserName().trimmingCharacters(in: .whitespaces)
        var a = ClipItem(text: name.isEmpty ? "Viele Grüße" : "Viele Grüße\n\(name)")
        a.title = "Grußformel"
        a.abbreviation = "#gruss"
        return [a]
    }

    private func scheduleSave() {
        guard loaded else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        // Nie geladen (z. B. Modul aus) → nichts schreiben, sonst wären die Textbausteine weg
        guard loaded else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(ClipboardFile(pinned: pinned, history: history, pageNames: pageNames)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Hinzufügen

    func addText(_ text: String, source: String?) {
        if let i = history.firstIndex(where: { $0.kind == .text && $0.text == text }) {
            var item = history.remove(at: i)
            item.date = Date()
            item.sourceApp = source ?? item.sourceApp
            history.insert(item, at: 0)
            return
        }
        var item = ClipItem(kind: .text, text: text)
        item.sourceApp = source
        history.insert(item, at: 0)
        trim()
    }

    func addImage(png: Data, pixelSize: NSSize, source: String?) {
        let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        if let i = history.firstIndex(where: { $0.imageHash == hash }) {
            var item = history.remove(at: i)
            item.date = Date()
            history.insert(item, at: 0)
            return
        }
        let name = UUID().uuidString + ".png"
        do {
            try png.write(to: clipsFolder.appendingPathComponent(name), options: .atomic)
        } catch { return }
        var item = ClipItem(kind: .image)
        item.imageFile = name
        item.imageHash = hash
        item.imageSize = "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
        item.sourceApp = source
        history.insert(item, at: 0)
        trim()
    }

    /// Gesicherte Aufnahme in den Verlauf (bei Bildern): Vorschaubild aus der Mitte, Länge und Größe.
    /// Die Videodatei selbst bleibt, wo sie ist – Entfernen aus dem Verlauf löscht sie nie.
    func addVideo(_ url: URL, source: String? = "Nimble") async {
        let path = url.standardizedFileURL.path
        if let i = history.firstIndex(where: { $0.kind == .video && $0.text == path }) {
            var item = history.remove(at: i)
            item.date = Date()
            history.insert(item, at: 0)
            return
        }
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        var pixel: CGSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) {
            let r = CGRect(origin: .zero, size: natural).applying(transform)
            pixel = CGSize(width: abs(r.width), height: abs(r.height))
        }
        guard let pixel else { return }   // kein Bild (z. B. nur Ton) → nicht in den Verlauf
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let at = CMTime(seconds: duration > 1 ? min(duration / 2, 2) : 0, preferredTimescale: 600)
        guard let cg = try? await generator.image(at: at).image,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        let name = UUID().uuidString + ".png"
        guard (try? png.write(to: clipsFolder.appendingPathComponent(name), options: .atomic)) != nil else { return }
        // Während des Ladens schon von anderer Stelle eingetragen?
        guard !history.contains(where: { $0.kind == .video && $0.text == path }) else {
            try? FileManager.default.removeItem(at: clipsFolder.appendingPathComponent(name))
            return
        }
        var item = ClipItem(kind: .video, text: path)
        item.imageFile = name
        item.imageSize = "\(Int(pixel.width)) × \(Int(pixel.height))"
        item.videoDuration = duration
        item.sourceApp = source
        history.insert(item, at: 0)
        trim()
    }

    private func trim() {
        guard history.count > historyLimit else { return }
        let removed = history[historyLimit...]
        history.removeLast(history.count - historyLimit)
        removed.forEach(deleteImageIfUnused)
    }

    // MARK: Ändern

    func item(id: UUID) -> ClipItem? {
        pinned.first { $0.id == id } ?? history.first { $0.id == id }
    }

    func isPinned(_ id: UUID) -> Bool { pinned.contains { $0.id == id } }

    /// Anheften bzw. lösen. Angeheftet wird auf `page`, ist sie voll, auf die nächste Seite mit Platz.
    /// false = alle Seiten voll
    @discardableResult
    func togglePin(_ id: UUID, page: Int) -> Bool {
        if isPinned(id) { unpin(id); return true }
        return pin(id, page: page)
    }

    @discardableResult
    func pin(_ id: UUID, page: Int) -> Bool {
        // Videos nicht anheften: die Datei liegt im Aufnahmeordner und kann verschwinden
        guard !isPinned(id), let i = history.firstIndex(where: { $0.id == id }), history[i].kind != .video,
              let p = pageWithSpace(preferring: page) else { return false }
        var item = history.remove(at: i)
        item.page = p
        pinned.append(item)
        return true
    }

    /// Von der Pinnwand zurück in den Verlauf (leere Bausteine verschwinden ganz)
    func unpin(_ id: UUID) {
        guard let i = pinned.firstIndex(where: { $0.id == id }) else { return }
        let item = pinned.remove(at: i)
        if item.kind == .text && item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        history.insert(item, at: 0)
        trim()
    }

    func delete(_ id: UUID) {
        if let i = pinned.firstIndex(where: { $0.id == id }) {
            deleteImageIfUnused(pinned.remove(at: i))
        } else if let i = history.firstIndex(where: { $0.id == id }) {
            deleteImageIfUnused(history.remove(at: i))
        }
    }

    /// Eintrag aus dem Verlauf wieder nach oben holen (nach dem Einfügen)
    func bump(_ id: UUID) {
        guard let i = history.firstIndex(where: { $0.id == id }), i > 0 else { return }
        var item = history.remove(at: i)
        item.date = Date()
        history.insert(item, at: 0)
    }

    /// Texte nach `textDays` Tagen, Bilder nach `imageHours` Stunden aus dem Verlauf entfernen
    func purge(textDays: Double, imageHours: Double) {
        let now = Date()
        let textLimit = textDays * 86_400, imageLimit = imageHours * 3_600
        let old = history.filter { item in
            let age = now.timeIntervalSince(item.date)
            return item.hasPicture ? age > imageLimit : age > textLimit
        }
        guard !old.isEmpty else { return }
        let ids = Set(old.map(\.id))
        history.removeAll { ids.contains($0.id) }
        old.forEach(deleteImageIfUnused)
    }

    func clearHistory() {
        let old = history
        history.removeAll()
        old.forEach(deleteImageIfUnused)
    }

    /// Nur Texte (`pictures: false`) oder nur Bilder & Videos (`pictures: true`) aus dem Verlauf löschen.
    /// Pins bleiben; Videodateien selbst bleiben liegen, nur ihr Vorschaubild geht.
    func clearHistory(pictures: Bool) {
        let old = history.filter { $0.hasPicture == pictures }
        guard !old.isEmpty else { return }
        history.removeAll { $0.hasPicture == pictures }
        old.forEach(deleteImageIfUnused)
    }

    /// Neuer, leerer Textbaustein am Ende von `page` (oder der nächsten Seite mit Platz)
    func addSnippet(page: Int) -> UUID? {
        guard let p = pageWithSpace(preferring: page) else { return nil }
        var item = ClipItem(text: "")
        item.page = p
        pinned.append(item)
        return item.id
    }

    func updatePinned(_ item: ClipItem) {
        guard let i = pinned.firstIndex(where: { $0.id == item.id }) else { return }
        pinned[i] = item
    }

    // MARK: Pinnwand-Seiten

    func items(onPage page: Int) -> [ClipItem] { pinned.filter { $0.page == page } }

    func count(onPage page: Int) -> Int { pinned.reduce(0) { $0 + ($1.page == page ? 1 : 0) } }

    /// `preferred`, wenn dort Platz ist, sonst die nächste Seite mit Platz (danach von vorn)
    func pageWithSpace(preferring preferred: Int) -> Int? {
        let n = max(pageCount, 1)
        for k in 0..<n {
            let p = (min(max(preferred, 0), n - 1) + k) % n
            if count(onPage: p) < Self.slotsPerPage { return p }
        }
        return nil
    }

    func pageName(_ page: Int) -> String {
        let custom = pageNames.indices.contains(page) ? pageNames[page].trimmingCharacters(in: .whitespaces) : ""
        return custom.isEmpty ? "Seite \(page + 1)" : custom
    }

    func customPageName(_ page: Int) -> String {
        pageNames.indices.contains(page) ? pageNames[page] : ""
    }

    func renamePage(_ page: Int, to name: String) {
        guard page >= 0 else { return }
        var names = pageNames
        while names.count <= page { names.append("") }
        names[page] = name
        pageNames = names
    }

    /// Innerhalb einer Seite an den Platz von `target` schieben (nach unten: dahinter, nach oben: davor)
    func movePinned(_ id: UUID, to target: UUID) {
        guard id != target, let from = pinned.firstIndex(where: { $0.id == id }),
              let to = pinned.firstIndex(where: { $0.id == target }),
              pinned[from].page == pinned[to].page else { return }
        let item = pinned.remove(at: from)
        pinned.insert(item, at: to)
    }

    /// Einen Platz nach oben (-1) oder unten (+1) innerhalb der Seite
    func movePinned(_ id: UUID, by delta: Int) {
        guard let item = pinned.first(where: { $0.id == id }) else { return }
        let page = items(onPage: item.page)
        guard let k = page.firstIndex(where: { $0.id == id }) else { return }
        let j = k + delta
        guard page.indices.contains(j) else { return }
        movePinned(id, to: page[j].id)
    }

    /// Auf eine andere Seite legen (ans Ende). false = Seite voll
    @discardableResult
    func moveToPage(_ id: UUID, page: Int) -> Bool {
        guard let i = pinned.firstIndex(where: { $0.id == id }) else { return false }
        if pinned[i].page == page { return true }
        guard count(onPage: page) < Self.slotsPerPage else { return false }
        var item = pinned.remove(at: i)
        item.page = page
        pinned.append(item)
        return true
    }

    private func deleteImageIfUnused(_ item: ClipItem) {
        guard let file = item.imageFile else { return }
        let stillUsed = (pinned + history).contains { $0.imageFile == file }
        guard !stillUsed else { return }
        imageCache[file] = nil
        thumbCache[file] = nil
        try? FileManager.default.removeItem(at: clipsFolder.appendingPathComponent(file))
    }

    // MARK: Bilder

    func image(for item: ClipItem) -> NSImage? {
        guard let file = item.imageFile else { return nil }
        if let cached = imageCache[file] { return cached }
        let image = NSImage(contentsOf: clipsFolder.appendingPathComponent(file))
        if let image { imageCache[file] = image }
        return image
    }

    /// Kleines Vorschaubild für die Listen (längste Seite höchstens `thumbPixels`). Das volle Bild würde beim Zeichnen
    /// ganz entpackt – ein Bildschirmfoto belegt so rund 23 MB, obwohl die Zeile nur 110 pt hoch ist.
    /// Volles Bild nur für große Vorschau, Bearbeiten, Texterkennung (`image(for:)`).
    func thumbnail(for item: ClipItem) -> NSImage? {
        guard let file = item.imageFile else { return nil }
        if let cached = thumbCache[file] { return cached }
        let image = Self.makeThumbnail(clipsFolder.appendingPathComponent(file))
        if let image { thumbCache[file] = image }
        return image
    }

    /// Reicht für Zeilen bis 110 pt Höhe auf Retina-Bildschirmen (16:10-Foto: 340 × 220 px sichtbar)
    nonisolated static let thumbPixels = 600

    nonisolated static func makeThumbnail(_ url: URL) -> NSImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: thumbPixels,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    func imageData(for item: ClipItem) -> Data? {
        guard let file = item.imageFile else { return nil }
        return try? Data(contentsOf: clipsFolder.appendingPathComponent(file))
    }

    // MARK: Kürzel

    /// Alle Einträge mit #Kürzel (angeheftete zuerst)
    var abbreviated: [ClipItem] {
        (pinned + history).filter { !$0.abbreviation.isEmpty && $0.kind == .text }
    }
}
