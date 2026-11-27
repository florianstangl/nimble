import AppKit
import CryptoKit

// MARK: - Daten

enum ClipKind: String, Codable {
    case text, image
}

/// Ein Eintrag der Zwischenablage. Angeheftete Einträge sind zugleich die Textbausteine
/// (mit optionalem Titel und #Kürzel).
struct ClipItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: ClipKind = .text
    var text: String = ""
    var imageFile: String?          // Dateiname in Application Support/Dost/clips
    var imageHash: String?
    var imageSize: String?          // z. B. „1280 × 720“
    var date = Date()
    var sourceApp: String?
    var title: String = ""
    var abbreviation: String = ""   // immer mit führendem #, oder leer

    enum CodingKeys: String, CodingKey {
        case id, kind, text, imageFile, imageHash, imageSize, date, sourceApp, title, abbreviation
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
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        sourceApp = try c.decodeIfPresent(String.self, forKey: .sourceApp)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        abbreviation = try c.decodeIfPresent(String.self, forKey: .abbreviation) ?? ""
    }

    /// Einzeilige Vorschau für Listen
    var preview: String {
        if kind == .image { return "Bild" + (imageSize.map { "  \($0)" } ?? "") }
        if !title.isEmpty { return title }
        let collapsed = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ⏎ ")
        return String(collapsed.prefix(160))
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
}

// MARK: - Speicher

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    @Published var pinned: [ClipItem] = [] { didSet { scheduleSave() } }
    @Published var history: [ClipItem] = [] { didSet { scheduleSave() } }

    var historyLimit = 200
    private var loaded = false
    private var saveTask: Task<Void, Never>?
    private var imageCache: [String: NSImage] = [:]

    private var fileURL: URL { AppPaths.file("clipboard.json") }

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
            pinned = file.pinned
            history = file.history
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
        guard let data = try? encoder.encode(ClipboardFile(pinned: pinned, history: history)) else { return }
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
            try png.write(to: AppPaths.clips.appendingPathComponent(name), options: .atomic)
        } catch { return }
        var item = ClipItem(kind: .image)
        item.imageFile = name
        item.imageHash = hash
        item.imageSize = "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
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

    func togglePin(_ id: UUID) {
        if let i = pinned.firstIndex(where: { $0.id == id }) {
            let item = pinned.remove(at: i)
            history.insert(item, at: 0)
            trim()
        } else if let i = history.firstIndex(where: { $0.id == id }) {
            let item = history.remove(at: i)
            pinned.append(item)
        }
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
            return item.kind == .image ? age > imageLimit : age > textLimit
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

    func addSnippet() -> UUID {
        var item = ClipItem(text: "")
        item.title = "Neuer Textbaustein"
        pinned.append(item)
        return item.id
    }

    func updatePinned(_ item: ClipItem) {
        guard let i = pinned.firstIndex(where: { $0.id == item.id }) else { return }
        pinned[i] = item
    }

    func movePinned(_ id: UUID, by delta: Int) {
        guard let i = pinned.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(i + delta, 0), pinned.count - 1)
        guard i != j else { return }
        let item = pinned.remove(at: i)
        pinned.insert(item, at: j)
    }

    private func deleteImageIfUnused(_ item: ClipItem) {
        guard let file = item.imageFile else { return }
        let stillUsed = (pinned + history).contains { $0.imageFile == file }
        guard !stillUsed else { return }
        imageCache[file] = nil
        try? FileManager.default.removeItem(at: AppPaths.clips.appendingPathComponent(file))
    }

    // MARK: Bilder

    func image(for item: ClipItem) -> NSImage? {
        guard let file = item.imageFile else { return nil }
        if let cached = imageCache[file] { return cached }
        let image = NSImage(contentsOf: AppPaths.clips.appendingPathComponent(file))
        if let image { imageCache[file] = image }
        return image
    }

    func imageData(for item: ClipItem) -> Data? {
        guard let file = item.imageFile else { return nil }
        return try? Data(contentsOf: AppPaths.clips.appendingPathComponent(file))
    }

    // MARK: Kürzel

    /// Alle Einträge mit #Kürzel (angeheftete zuerst)
    var abbreviated: [ClipItem] {
        (pinned + history).filter { !$0.abbreviation.isEmpty && $0.kind == .text }
    }
}
