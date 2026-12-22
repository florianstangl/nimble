import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Symbol eines Links

/// Zeichnet das Symbol eines Links: Farbfläche in App-Symbol-Form mit weißem SF Symbol – oder ein eigenes Bild.
@MainActor
enum LinkIcon {
    static let defaultColor = "#3B82F6"

    /// Auswahl im Editor (nur Symbole, die es auf diesem macOS gibt, werden angezeigt)
    static let symbols: [String] = [
        "globe", "link", "safari", "house", "envelope", "calendar", "doc.text", "folder",
        "newspaper", "book", "bookmark", "graduationcap", "briefcase", "chart.bar", "chart.line.uptrend.xyaxis", "creditcard",
        "cart", "bag", "music.note", "play.rectangle", "tv", "photo", "camera", "map",
        "airplane", "car", "bicycle", "figure.walk", "mountain.2", "leaf", "cup.and.saucer", "fork.knife",
        "bubble.left.and.bubble.right", "phone", "person.2", "building.2", "cloud", "lock", "key", "gearshape",
        "hammer", "wrench.and.screwdriver", "terminal", "chevron.left.forwardslash.chevron.right", "checklist", "list.bullet", "pencil", "paintbrush",
        "heart", "star", "flag", "bolt", "sparkles", "wand.and.stars", "gamecontroller", "pawprint", "lightbulb",
    ].filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }

    static let colors: [String] = [
        "#3B82F6", "#007AFF", "#5AC8FA", "#34C759", "#30B0A0", "#FFCC00",
        "#FF9500", "#FF3B30", "#FF2D55", "#AF52DE", "#8E8E93", "#1C1C1E",
    ]

    private static var cache: [String: NSImage] = [:]

    static func image(for item: DockItem) -> NSImage {
        image(symbol: item.symbol, colorHex: item.colorHex, iconFile: item.iconFile)
    }

    static func image(symbol: String?, colorHex: String?, iconFile: String?) -> NSImage {
        if let iconFile, let custom = customImage(iconFile) { return custom }
        let sym = symbol ?? "globe"
        let hex = colorHex ?? defaultColor
        let key = "\(sym)|\(hex)"
        if let cached = cache[key] { return cached }
        let img = render(symbol: sym, color: NSColor(hex: hex) ?? .systemBlue)
        cache[key] = img
        return img
    }

    private static func customImage(_ file: String) -> NSImage? {
        let key = "file|\(file)"
        if let cached = cache[key] { return cached }
        guard let img = NSImage(contentsOf: AppPaths.icons.appendingPathComponent(file)) else { return nil }
        cache[key] = img
        return img
    }

    /// Wie ein macOS-App-Symbol: abgerundete Fläche mit leichtem Verlauf, Symbol in Weiß
    private static func render(symbol: String, color: NSColor) -> NSImage {
        let size: CGFloat = 256
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let body = NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 0.1, dy: size * 0.1)
            let shape = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
            let base = color.usingColorSpace(.sRGB) ?? color
            let top = base.blended(withFraction: 0.18, of: .white) ?? base
            let bottom = base.blended(withFraction: 0.12, of: .black) ?? base
            NSGradient(starting: top, ending: bottom)?.draw(in: shape, angle: -90)
            let config = NSImage.SymbolConfiguration(pointSize: size * 0.34, weight: .medium)
                .applying(.init(paletteColors: [.white]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let g = glyph.size
                let scale = min(1, body.width * 0.6 / max(g.width, g.height))
                let w = g.width * scale, h = g.height * scale
                glyph.draw(in: NSRect(x: body.midX - w / 2, y: body.midY - h / 2, width: w, height: h))
            }
            return true
        }
    }

    /// Eigenes Bild übernehmen: auf 256 px verkleinert als PNG in den Nimble-Ordner „icons“ kopieren
    static func importImage(from url: URL) -> String? {
        guard let source = NSImage(contentsOf: url) else { return nil }
        let side = 256
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = source.size
        let scale = min(CGFloat(side) / max(s.width, 1), CGFloat(side) / max(s.height, 1))
        let w = s.width * scale, h = s.height * scale
        source.draw(in: NSRect(x: (CGFloat(side) - w) / 2, y: (CGFloat(side) - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let name = UUID().uuidString + ".png"
        do {
            try png.write(to: AppPaths.icons.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        return name
    }
}

// MARK: - Link anlegen und bearbeiten

@MainActor
final class LinkDraft: ObservableObject, Identifiable {
    let id = UUID()
    let dockID: UUID
    let itemID: UUID?           // nil = neuer Link
    @Published var address: String
    @Published var title: String
    @Published var symbol: String
    @Published var colorHex: String
    @Published var iconFile: String?

    init(dockID: UUID, item: DockItem?) {
        self.dockID = dockID
        itemID = item?.id
        address = item?.path ?? ""
        title = item?.title ?? ""
        symbol = item?.symbol ?? "globe"
        colorHex = item?.colorHex ?? LinkIcon.defaultColor
        iconFile = item?.iconFile
    }

    /// Makro-Kachel: Nur Symbol und Farbe lassen sich ändern, der Name kommt vom Makro
    var isMacro: Bool { address.hasPrefix(DockItem.macroScheme) }
    var normalized: String? { isMacro ? address : DockItem.normalizeLink(address) }
}

/// Welcher Link gerade im Editor ist – auch aus dem Kontextmenü eines Docks heraus
@MainActor
final class LinkEditing: ObservableObject {
    static let shared = LinkEditing()
    @Published var draft: LinkDraft?

    func begin(dockID: UUID, item: DockItem? = nil) {
        draft = LinkDraft(dockID: dockID, item: item)
    }

    func save(_ draft: LinkDraft, into store: DockStore) {
        guard let address = draft.normalized, let d = store.index(of: draft.dockID) else { return }
        let title = draft.title.trimmingCharacters(in: .whitespaces)
        var item = DockItem.link(address, title: title.isEmpty ? nil : title,
                                 symbol: draft.symbol, colorHex: draft.colorHex)
        item.iconFile = draft.iconFile
        var items = store.config.docks[d].items
        if let id = draft.itemID, let i = items.firstIndex(where: { $0.id == id }) {
            item.id = id
            items[i] = item
        } else {
            items.append(item)
        }
        store.config.docks[d].items = items
        self.draft = nil
    }
}

struct LinkEditorView: View {
    @ObservedObject var draft: LinkDraft
    @ObservedObject var store: DockStore
    let onClose: () -> Void

    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: LinkIcon.image(symbol: draft.symbol, colorHex: draft.colorHex, iconFile: draft.iconFile))
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.isMacro ? "Symbol für „\(draft.title)“" : draft.itemID == nil ? "Link hinzufügen" : "Link bearbeiten").font(.headline)
                    Text(draft.isMacro ? "Ein Klick im Dock startet das Makro." : "Ein Klick im Dock öffnet die Adresse im Standardbrowser.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !draft.isMacro {
              VStack(alignment: .leading, spacing: 6) {
                TextField("Adresse, z. B. leben-offroad.de", text: $draft.address)
                    .textFieldStyle(.roundedBorder)
                if !draft.address.isEmpty && draft.normalized == nil {
                    Text("Das sieht nicht nach einer Web-Adresse aus.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                TextField("Name (leer = Adresse)", text: $draft.title)
                    .textFieldStyle(.roundedBorder)
              }
            }

            Text("Symbol").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(LinkIcon.symbols, id: \.self) { name in
                    let selected = draft.iconFile == nil && draft.symbol == name
                    Button {
                        draft.symbol = name
                        draft.iconFile = nil
                    } label: {
                        Image(systemName: name)
                            .font(.system(size: 13))
                            .frame(width: 30, height: 28)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(selected ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .help(name)
                }
            }

            HStack(spacing: 6) {
                ForEach(LinkIcon.colors, id: \.self) { hex in
                    Button {
                        draft.colorHex = hex
                        draft.iconFile = nil
                    } label: {
                        Circle()
                            .fill(Color(nsColor: NSColor(hex: hex) ?? .gray))
                            .frame(width: 20, height: 20)
                            .overlay(Circle().stroke(Color.primary.opacity(draft.colorHex == hex ? 0.9 : 0), lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.plain)
                }
                ColorPicker("", selection: Binding(
                    get: { Color(nsColor: NSColor(hex: draft.colorHex) ?? .systemBlue) },
                    set: { draft.colorHex = NSColor($0).hexString; draft.iconFile = nil }
                ), supportsOpacity: false)
                .labelsHidden()
                .help("Eigene Farbe")
            }

            HStack {
                Button("Eigenes Bild wählen …") { chooseImage() }
                if draft.iconFile != nil {
                    Button("Bild entfernen") { draft.iconFile = nil }
                }
            }
            .controlSize(.small)

            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.itemID == nil ? "Hinzufügen" : "Sichern") {
                    LinkEditing.shared.save(draft, into: store)
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.normalized == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .icns, .gif, .bmp, .svg]
        panel.allowsMultipleSelection = false
        panel.message = "Bild für das Symbol wählen – es wird auf 256 × 256 Pixel verkleinert und in Nimble gespeichert."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let file = LinkIcon.importImage(from: url) {
            draft.iconFile = file
        } else {
            NSSound.beep()
        }
    }
}
