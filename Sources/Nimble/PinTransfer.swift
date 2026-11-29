import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Datei mit den angehefteten Einträgen der Pinnwand – zum Sichern und Teilen.
/// Enthält nur die Pins (Texte, Titel, #Kürzel, Seiten, Bilder), nie den Verlauf.
struct PinExport: Codable {
    var format = "nimble-pins"
    var formatVersion = 1
    var appVersion: String
    var created: Date
    var pageNames: [String]
    var pins: [Pin]

    struct Pin: Codable {
        var kind: ClipKind
        var text: String
        var title: String
        var abbreviation: String
        var page: Int
        var imageSize: String?
        /// PNG als Base64 (nur bei Bildern)
        var image: String?
    }
}

@MainActor
enum PinTransfer {

    // MARK: Exportieren

    static func export() {
        NSApp.activate(ignoringOtherApps: true)
        let store = ClipboardStore.shared
        store.loadIfNeeded()
        let pins: [PinExport.Pin] = store.pinned.compactMap { item in
            var pin = PinExport.Pin(kind: item.kind, text: item.text, title: item.title,
                                    abbreviation: item.abbreviation, page: item.page, imageSize: item.imageSize)
            if item.kind == .image {
                guard let file = item.imageFile,
                      let data = try? Data(contentsOf: AppPaths.clips.appendingPathComponent(file)) else { return nil }
                pin.image = data.base64EncodedString()
            }
            return pin
        }
        guard !pins.isEmpty else {
            info("Keine Pins vorhanden", "Hefte zuerst Einträge an die Pinnwand an (Stecknadel im Fenster der Zwischenablage).")
            return
        }
        let file = PinExport(appVersion: Updater.currentVersion, created: Date(), pageNames: store.pageNames, pins: pins)

        let panel = NSSavePanel()
        panel.title = "Pins exportieren"
        panel.message = "Nur die angehefteten Einträge mit Titeln, #Kürzeln und Seiten. Der Verlauf bleibt privat."
        panel.prompt = "Exportieren"
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "Nimble-Pins \(day).json"
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(file).write(to: url, options: .atomic)
            info("Pins exportiert", "\(count(pins.count)) liegen jetzt in „\(url.lastPathComponent)“. Zum Laden auf einem anderen Mac: Einstellungen → Zwischenablage → „Pins importieren …“.")
        } catch {
            info("Exportieren nicht möglich", error.localizedDescription, warning: true)
        }
    }

    // MARK: Importieren

    static func `import`() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Pins importieren"
        panel.message = "Wähle eine Datei „Nimble-Pins ….json“."
        panel.prompt = "Importieren"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let file = try? decoder.decode(PinExport.self, from: data), file.format == "nimble-pins" else {
            info("Keine Pin-Datei", "„\(url.lastPathComponent)“ enthält keine exportierten Pins von Nimble.", warning: true)
            return
        }

        let store = ClipboardStore.shared
        store.loadIfNeeded()
        var replace = false
        if !store.pinned.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(count(file.pins.count)) importieren"
            alert.informativeText = "„Hinzufügen“ ergänzt deine Pinnwand, gleiche Einträge kommen nicht doppelt.\n„Ersetzen“ löst deine bisherigen \(count(store.pinned.count)) von der Pinnwand – sie bleiben im Verlauf."
            alert.addButton(withTitle: "Hinzufügen")
            alert.addButton(withTitle: "Ersetzen")
            alert.addButton(withTitle: "Abbrechen")
            switch alert.runModal() {
            case .alertFirstButtonReturn: replace = false
            case .alertSecondButtonReturn: replace = true
            default: return
            }
        }
        let result = apply(file, to: store, replace: replace)
        var text = "\(count(result.added)) auf der Pinnwand."
        if result.skipped > 0 { text += " \(result.skipped) waren schon vorhanden." }
        if result.full > 0 { text += " \(result.full) passten nicht mehr – die Pinnwand ist voll (mehr Seiten unter „Seiten der Pinnwand“)." }
        if result.clearedAbbreviations > 0 { text += " Bei \(result.clearedAbbreviations) war das #Kürzel schon vergeben und wurde weggelassen." }
        info("Pins importiert", text)
    }

    struct Result { var added = 0, skipped = 0, full = 0, clearedAbbreviations = 0 }

    /// Fügt die Pins ein (ohne Dialoge – auch für Tests)
    @discardableResult
    static func apply(_ file: PinExport, to store: ClipboardStore, replace: Bool) -> Result {
        var result = Result()
        if replace {
            // Bisherige Pins wandern in den Verlauf statt verloren zu gehen
            let old = store.pinned
            store.pinned = []
            store.history.insert(contentsOf: old.map { var i = $0; i.page = -1; return i }, at: 0)
            store.pageNames = []
        }
        for pin in file.pins {
            let duplicate = store.pinned.contains { have in
                have.kind == pin.kind && have.title == pin.title &&
                (pin.kind == .text ? have.text == pin.text : have.imageHash == pin.image.flatMap { Data(base64Encoded: $0) }.map(hash))
            }
            if duplicate { result.skipped += 1; continue }
            guard let page = store.pageWithSpace(preferring: pin.page) else { result.full += 1; continue }
            var item = ClipItem(kind: pin.kind, text: pin.text)
            item.title = pin.title
            item.page = page
            item.sourceApp = "Import"
            let abbr = ClipItem.normalizeAbbreviation(pin.abbreviation)
            if !abbr.isEmpty, store.pinned.contains(where: { $0.abbreviation == abbr }) {
                result.clearedAbbreviations += 1
            } else {
                item.abbreviation = abbr
            }
            if pin.kind == .image {
                guard let b64 = pin.image, let png = Data(base64Encoded: b64) else { result.skipped += 1; continue }
                let name = UUID().uuidString + ".png"
                guard (try? png.write(to: AppPaths.clips.appendingPathComponent(name), options: .atomic)) != nil else { continue }
                item.imageFile = name
                item.imageHash = hash(png)
                item.imageSize = pin.imageSize
            }
            store.pinned.append(item)
            result.added += 1
            // Seitennamen übernehmen, wo noch keiner vergeben ist
            if file.pageNames.indices.contains(pin.page), page == pin.page,
               store.customPageName(page).trimmingCharacters(in: .whitespaces).isEmpty,
               !file.pageNames[pin.page].isEmpty {
                store.renamePage(page, to: file.pageNames[pin.page])
            }
        }
        store.save()
        return result
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 Pin" : "\(n) Pins" }

    private static func info(_ title: String, _ text: String, warning: Bool = false) {
        let alert = NSAlert()
        if warning { alert.alertStyle = .warning }
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
