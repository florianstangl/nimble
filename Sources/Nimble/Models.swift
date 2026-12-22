import Foundation
import Carbon

enum DockOrientation: String, Codable, CaseIterable, Identifiable {
    case horizontal, vertical
    var id: String { rawValue }
    var label: String { self == .horizontal ? "Waagerecht" : "Senkrecht" }
}

enum DockMode: String, Codable, CaseIterable, Identifiable {
    case pinned, popup
    var id: String { rawValue }
    var label: String { self == .pinned ? "Fest platziert" : "Pop-up an der Maus" }
}

enum DockLevel: String, Codable, CaseIterable, Identifiable {
    case front, desktop
    var id: String { rawValue }
    var label: String { self == .front ? "Immer im Vordergrund" : "Auf dem Schreibtisch (hinter Fenstern)" }
}

enum DockCollapse: String, Codable, CaseIterable, Identifiable {
    case never, icon, stack
    var id: String { rawValue }
    var label: String {
        switch self {
        case .never: return "Nie"
        case .icon: return "Zu einem neutralen Symbol"
        case .stack: return "Als Stapel (fächert beim Drüberfahren auf)"
        }
    }
}

enum DockExpand: String, Codable, CaseIterable, Identifiable {
    case line, radial
    var id: String { rawValue }
    var label: String { self == .line ? "In einer Reihe" : "Rund um die Mitte (kürzeste Mauswege)" }
}

/// Wo das eingeklappte Dock liegt – das Auffächern geht in die andere Richtung
enum DockAnchor: String, Codable, CaseIterable, Identifiable {
    case start, end
    var id: String { rawValue }
    func label(horizontal: Bool) -> String {
        switch (self, horizontal) {
        case (.start, true): return "Links (fächert nach rechts auf)"
        case (.end, true): return "Rechts (fächert nach links auf)"
        case (.start, false): return "Oben (fächert nach unten auf)"
        case (.end, false): return "Unten (fächert nach oben auf)"
        }
    }
}

enum DockBackground: String, Codable, CaseIterable, Identifiable {
    case liquidGlass, frosted, dark, solid, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .liquidGlass: return "Liquid Glass"
        case .frosted: return "Milchglas (hell/dunkel automatisch)"
        case .dark: return "Dunkles Glas"
        case .solid: return "Einfarbig"
        case .none: return "Unsichtbar (nur Symbole)"
        }
    }
}

// MARK: - Tastenkürzel

struct HotKeyCombo: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int      // Carbon-Modifier (controlKey, optionKey, shiftKey, cmdKey)
    var keyLabel: String
    /// Statt einer Taste eine Maustaste (2 = Mausrad, 3 = Zurück, 4 = Vor, …), nil = Tastatur
    var mouseButton: Int? = nil
    /// Statt einer Taste eine Touchpad-Geste (`TrackpadGesture.rawValue`), nil = keine
    var gesture: String? = nil

    /// Für Vergleiche und „hat sich etwas geändert?“
    var signature: String { "\(keyCode)-\(modifiers)-\(mouseButton ?? -1)-\(gesture ?? "")" }

    /// Kürzel aus einer Touchpad-Geste, allein oder mit ⌃ ⌥ ⇧ ⌘
    init(gesture: TrackpadGesture, modifiers: Int) {
        self.init(keyCode: -1, modifiers: modifiers, keyLabel: gesture.label, gesture: gesture.rawValue)
    }

    init(keyCode: Int, modifiers: Int, keyLabel: String, mouseButton: Int? = nil, gesture: String? = nil) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
        self.mouseButton = mouseButton
        self.gesture = gesture
    }

    var trackpadGesture: TrackpadGesture? { gesture.flatMap(TrackpadGesture.init(rawValue:)) }

    func sameKeys(as other: HotKeyCombo?) -> Bool { other?.signature == signature }

    static func mouseLabel(_ button: Int) -> String {
        switch button {
        case 2: return "Mausrad-Klick"
        case 3: return "Maus-Zurück"
        case 4: return "Maus-Vor"
        default: return "Maustaste \(button + 1)"
        }
    }

    var display: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + ((mouseButton != nil || gesture != nil) && !s.isEmpty ? " " : "") + keyLabel
    }

    /// Maustaste ohne ⌃ ⌥ ⇧ ⌘ – Nimble fängt sie dann in jeder App ab
    var isBareMouseButton: Bool { mouseButton != nil && modifiers == 0 }

    /// Hinweis, was eine Maustaste allein anderswo kostet (nil = nichts zu sagen)
    var bareMouseWarning: String? {
        guard isBareMouseButton, let button = mouseButton else { return nil }
        switch button {
        case 2: return "Der Mausrad-Klick gehört dann Nimble – in Browsern öffnet er z. B. keine Links mehr in neuen Tabs. Mit ⌥ dazu bleibt er frei."
        case 3, 4: return "Die Taste gehört dann Nimble – Browser blättern damit nicht mehr zurück/vor. Mit ⌥ dazu bleibt sie frei."
        default: return nil
        }
    }

    /// Hinweis, wenn macOS dieselbe Geste gerade selbst nutzt (dann passiert beides)
    var gestureWarning: String? {
        guard let use = trackpadGesture?.systemUse else { return nil }
        return "macOS nutzt diese Geste gerade für „\(use)“ – dann passiert beides. Abschalten unter Systemeinstellungen → Trackpad (Ziehen mit drei Fingern: Bedienungshilfen → Zeigersteuerung)."
    }

    static let digitKeyCodes: [Int] = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                       kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// ⌃⌥1 … ⌃⌥9
    static func controlOptionDigit(_ n: Int) -> HotKeyCombo? {
        guard (1...9).contains(n) else { return nil }
        return HotKeyCombo(keyCode: digitKeyCodes[n - 1], modifiers: controlKey | optionKey, keyLabel: "\(n)")
    }

    static let toggleAllDefault = HotKeyCombo(keyCode: kVK_ANSI_0, modifiers: controlKey | optionKey, keyLabel: "0")
    static let micDefault = HotKeyCombo(keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey, keyLabel: "M")
}

// MARK: - Inhalt eines Docks

enum DockItemKind: String, Codable {
    case item, separator
    case link          // Web-Adresse (oder mailto: usw.); die Adresse steht in `path`
}

struct DockItem: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var kind: DockItemKind = .item
    var path: String = ""
    /// Nur bei Links: eigener Name, Symbol (SF Symbol) mit Farbe oder ein eigenes Bild (Dateiname in `icons/`)
    var title: String?
    var symbol: String?
    var colorHex: String?
    var iconFile: String?

    init(path: String) {
        self.path = path
    }

    static func link(_ address: String, title: String? = nil, symbol: String = "globe", colorHex: String = "#3B82F6") -> DockItem {
        var item = DockItem(path: address)
        item.kind = .link
        item.title = title
        item.symbol = symbol
        item.colorHex = colorHex
        return item
    }

    /// Eingetippte Adresse in einen öffnbaren Link verwandeln („example.org“ → „https://example.org“)
    static func normalizeLink(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        let full = s.contains("://") || s.lowercased().hasPrefix("mailto:") ? s : "https://" + s
        guard let url = URL(string: full), let scheme = url.scheme, !scheme.isEmpty else { return nil }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, host.contains(".") || host == "localhost" else { return nil }
        }
        guard scheme != "file" else { return nil }
        return full
    }

    static func separator() -> DockItem {
        var s = DockItem(path: "")
        s.kind = .separator
        return s
    }

    enum CodingKeys: String, CodingKey { case id, kind, path, title, symbol, colorHex, iconFile }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(DockItemKind.self, forKey: .kind) ?? .item
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        iconFile = try c.decodeIfPresent(String.self, forKey: .iconFile)
    }

    var isSeparator: Bool { kind == .separator }
    var isLink: Bool { kind == .link }

    // Makro-Kachel: gespeichert als Link „nimble-makro:<ID>“. Bewusst keine eigene Art in `DockItemKind` –
    // ältere Nimble-Versionen könnten die ganze Einstellungsdatei sonst nicht mehr lesen.
    static let macroScheme = "nimble-makro:"
    var isMacro: Bool { isLink && path.hasPrefix(Self.macroScheme) }
    var macroID: UUID? { isMacro ? UUID(uuidString: String(path.dropFirst(Self.macroScheme.count))) : nil }

    static func macro(_ macro: Macro) -> DockItem {
        link(macroScheme + macro.id.uuidString, title: macro.displayName,
             symbol: macro.slack != nil ? "bubble.left.and.bubble.right" : "wand.and.stars", colorHex: "#AF52DE")
    }
    var url: URL {
        if isLink { return URL(string: path) ?? URL(string: "about:blank")! }
        return URL(fileURLWithPath: path)
    }
    /// Kurzform der Adresse ohne „https://www.“
    var linkHost: String {
        guard isLink else { return "" }
        if isMacro { return "Makro" }
        if let host = url.host { return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        return path
    }
    var name: String {
        if isSeparator { return "Trennstrich" }
        if isLink {
            let t = (title ?? "").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? linkHost : t
        }
        return url.deletingPathExtension().lastPathComponent
    }
    var exists: Bool { isSeparator || isLink || FileManager.default.fileExists(atPath: path) }
    var isApp: Bool { !isLink && url.pathExtension == "app" }
    var isFolder: Bool {
        guard !isSeparator, !isLink, !isApp else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

// MARK: - Design (Größe & Aussehen) – pro Dock oder global für alle

struct DockStyle: Codable, Equatable {
    var iconSize: Double = 48
    var iconZoom: Double = 1.15      // vergrößert das Symbol innerhalb seines Platzes
    var padding: Double = 6
    var spacing: Double = 6
    var showTitle: Bool = false
    var background: DockBackground = .liquidGlass
    var backgroundOpacity: Double = 1.0
    var tintHex: String = "#FFFFFF"
    var tintStrength: Double = 0.0
    var cornerRadius: Double = 18
    var border: Bool = false
    var shadow: Bool = false
    /// Magnet-Effekt: Symbole wachsen unter der Maus wie im macOS-Dock (0 = aus, sonst Maximalfaktor)
    var magnify: Double = 0

    /// Magnet-Effekt aktiv – offene Leisten laufen dann über den Fächer (`FanView`) statt über den Stapel
    var magnifies: Bool { magnify > 1.01 }

    init() {}

    enum CodingKeys: String, CodingKey {
        case iconSize, iconZoom, padding, spacing, showTitle
        case background, backgroundOpacity, tintHex, tintStrength, cornerRadius, border, shadow, magnify
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DockStyle()
        iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? d.iconSize
        iconZoom = try c.decodeIfPresent(Double.self, forKey: .iconZoom) ?? d.iconZoom
        magnify = try c.decodeIfPresent(Double.self, forKey: .magnify) ?? 0
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? d.padding
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing) ?? d.spacing
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? d.showTitle
        background = try c.decodeIfPresent(DockBackground.self, forKey: .background) ?? d.background
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity
        tintHex = try c.decodeIfPresent(String.self, forKey: .tintHex) ?? d.tintHex
        tintStrength = try c.decodeIfPresent(Double.self, forKey: .tintStrength) ?? d.tintStrength
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius
        border = try c.decodeIfPresent(Bool.self, forKey: .border) ?? d.border
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
    }
}

// MARK: - Ein Dock

struct DockConfig: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var items: [DockItem] = []
    var orientation: DockOrientation = .horizontal
    var mode: DockMode = .pinned
    var level: DockLevel = .front
    var hotKey: HotKeyCombo? = nil
    var visible: Bool = true
    var useGlobalStyle: Bool = true
    var style = DockStyle()
    var collapse: DockCollapse = .never
    var expand: DockExpand = .line
    var anchor: DockAnchor = .start
    var radius: Double = 0              // Kreis-Radius in pt, 0 = automatisch
    var symbolHex: String = "#3B82F6"
    /// Symbol im Knopf (SF-Symbol-Name aus `DockKnobSymbols`), nil = schlichter Knopf nur in Farbe
    var knobSymbol: String? = nil
    /// Größe des Knopfs (eingeklappt und in der Kreismitte), 1 = Standard
    var knobScale: Double = 1
    /// Von „macOS-Dock aufteilen“ angelegt – „Zurücksetzen“ entfernt genau diese Docks wieder
    var fromSplit: Bool = false

    /// Obere linke Ecke in globalen Bildschirmkoordinaten
    var originX: Double? = nil
    var originY: Double? = nil

    init(name: String, items: [DockItem] = []) {
        self.name = name
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id, name, items, orientation, mode, level, hotKey, visible, useGlobalStyle, style, collapse, expand, anchor, radius, symbolHex, knobSymbol, knobScale, originX, originY, fromSplit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DockConfig(name: "Dock")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        items = try c.decodeIfPresent([DockItem].self, forKey: .items) ?? []
        orientation = try c.decodeIfPresent(DockOrientation.self, forKey: .orientation) ?? d.orientation
        mode = try c.decodeIfPresent(DockMode.self, forKey: .mode) ?? d.mode
        level = try c.decodeIfPresent(DockLevel.self, forKey: .level) ?? d.level
        hotKey = try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? d.visible
        useGlobalStyle = try c.decodeIfPresent(Bool.self, forKey: .useGlobalStyle) ?? true
        collapse = try c.decodeIfPresent(DockCollapse.self, forKey: .collapse) ?? .never
        expand = try c.decodeIfPresent(DockExpand.self, forKey: .expand) ?? .line
        anchor = try c.decodeIfPresent(DockAnchor.self, forKey: .anchor) ?? .start
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 0
        symbolHex = try c.decodeIfPresent(String.self, forKey: .symbolHex) ?? "#3B82F6"
        knobSymbol = try c.decodeIfPresent(String.self, forKey: .knobSymbol)
        knobScale = min(max(try c.decodeIfPresent(Double.self, forKey: .knobScale) ?? 1, 0.6), 2)
        fromSplit = try c.decodeIfPresent(Bool.self, forKey: .fromSplit) ?? false
        originX = try c.decodeIfPresent(Double.self, forKey: .originX)
        originY = try c.decodeIfPresent(Double.self, forKey: .originY)
        if let saved = try c.decodeIfPresent(DockStyle.self, forKey: .style) {
            style = saved
        } else {
            // Version 0.2 hat die Design-Werte direkt im Dock gespeichert
            style = try DockStyle(from: decoder)
        }
    }
}

// MARK: - Dock-Art: eine Wahl statt drei voneinander abhängiger Schalter

/// Die fünf sinnvollen Kombinationen aus `mode`, `collapse` und `expand`.
/// Gespeichert werden weiter die drei Einzelwerte (alte docks.json laden unverändert).
enum DockKind: String, CaseIterable, Identifiable {
    case bar, foldBar, foldCircle, popupBar, popupCircle
    var id: String { rawValue }

    var title: String {
        switch self {
        case .bar: return "Leiste"
        case .foldBar: return "Klappleiste"
        case .foldCircle: return "Klappkreis"
        case .popupBar: return "Leiste an der Maus"
        case .popupCircle: return "Kreis an der Maus"
        }
    }

    var summary: String {
        switch self {
        case .bar: return "Fest am Bildschirm und immer offen – wie das normale Dock."
        case .foldBar: return "Fest am Bildschirm, eingeklappt als Knopf oder Stapel. Klappt beim Drüberfahren zur Reihe auf."
        case .foldCircle: return "Fest am Bildschirm, eingeklappt als Knopf oder Stapel. Fächert beim Drüberfahren im Kreis auf."
        case .popupBar: return "Unsichtbar, bis du das Kürzel drückst – dann erscheint die Reihe direkt an der Maus."
        case .popupCircle: return "Unsichtbar, bis du das Kürzel drückst – dann liegen die Apps im Kreis um die Maus. Kürzeste Wege."
        }
    }

    var symbol: String {
        switch self {
        case .bar: return "dock.rectangle"
        case .foldBar: return "square.stack.3d.up"
        case .foldCircle: return "circle.grid.cross"
        case .popupBar: return "cursorarrow.click"
        case .popupCircle: return "cursorarrow.rays"
        }
    }

    var isPopup: Bool { self == .popupBar || self == .popupCircle }
    var isCircle: Bool { self == .foldCircle || self == .popupCircle }
    var isFoldable: Bool { self == .foldBar || self == .foldCircle }
}

extension DockConfig {
    var kind: DockKind {
        get {
            if mode == .popup { return expand == .radial ? .popupCircle : .popupBar }
            if collapse == .never { return .bar }
            return expand == .radial ? .foldCircle : .foldBar
        }
        set {
            switch newValue {
            case .bar:
                mode = .pinned; collapse = .never; expand = .line
            case .foldBar, .foldCircle:
                mode = .pinned
                if collapse == .never { collapse = .icon }
                expand = newValue == .foldCircle ? .radial : .line
            case .popupBar:
                mode = .popup; expand = .line
            case .popupCircle:
                mode = .popup; expand = .radial
            }
            if mode == .pinned { visible = true }
            // „Klappt auf nach“ gibt es nur bei der Klappleiste – sonst würde eine alte Wahl die Lage verschieben
            if newValue != .foldBar { anchor = .start }
            // Kreise kennen keine Trennstriche
            if newValue.isCircle { items.removeAll { $0.isSeparator } }
        }
    }
}

/// Fertige Stile – setzen Hintergrund, Rand und Schatten passend zueinander
enum DockLook: String, CaseIterable, Identifiable {
    case glass, frosted, dark, solid, none
    var id: String { rawValue }

    var title: String {
        switch self {
        case .glass: return "Glas"
        case .frosted: return "Milchglas"
        case .dark: return "Dunkel"
        case .solid: return "Farbe"
        case .none: return "Ohne"
        }
    }

    var background: DockBackground {
        switch self {
        case .glass: return .liquidGlass
        case .frosted: return .frosted
        case .dark: return .dark
        case .solid: return .solid
        case .none: return .none
        }
    }

    init(_ background: DockBackground) {
        self = DockLook.allCases.first { $0.background == background } ?? .glass
    }

    func apply(to style: inout DockStyle) {
        style.background = background
        style.backgroundOpacity = self == .dark ? 0.9 : 1.0
        style.border = self == .frosted
        style.shadow = self == .dark || self == .solid
    }
}

// MARK: - Systemwerte in der Menüleiste
// (Systemkachel, Systemkonsole und Bewegung sind seit 0.33 in der eigenen App „Puls“)

struct StatsConfig: Codable {
    var menuBar: Bool = true
    var showCPU: Bool = true
    var showGPU: Bool = true
    var showRAM: Bool = true
    var showDisk: Bool = true
    var showBattery: Bool = true
    var showFan: Bool = true
    var colorful: Bool = false

    init() {}

    enum CodingKeys: String, CodingKey {
        case menuBar, showCPU, showGPU, showRAM, showDisk, showBattery, showFan, colorful
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StatsConfig()
        menuBar = try c.decodeIfPresent(Bool.self, forKey: .menuBar) ?? d.menuBar
        showCPU = try c.decodeIfPresent(Bool.self, forKey: .showCPU) ?? d.showCPU
        showGPU = try c.decodeIfPresent(Bool.self, forKey: .showGPU) ?? d.showGPU
        showRAM = try c.decodeIfPresent(Bool.self, forKey: .showRAM) ?? d.showRAM
        showDisk = try c.decodeIfPresent(Bool.self, forKey: .showDisk) ?? d.showDisk
        showBattery = try c.decodeIfPresent(Bool.self, forKey: .showBattery) ?? d.showBattery
        showFan = try c.decodeIfPresent(Bool.self, forKey: .showFan) ?? d.showFan
        colorful = try c.decodeIfPresent(Bool.self, forKey: .colorful) ?? d.colorful
    }
}

// MARK: - Module

struct ModulesConfig: Codable, Equatable {
    var docks: Bool = true
    var system: Bool = true      // Systemwerte in der Menüleiste
    var clipboard: Bool = true
    var shelf: Bool = true       // Ablage für Dateien (mit ⌘X im Finder) – eigenes Modul, geht auch allein
    var recorder: Bool = false   // Bildschirmaufnahme (ab macOS 15), anfangs aus
    var mic: Bool = false        // Mikrofon-Symbol in der Menüleiste, anfangs aus
    var macros: Bool = false     // Makros (mehrere Schritte mit einem Kürzel), anfangs aus

    init() {}

    enum CodingKeys: String, CodingKey { case docks, system, clipboard, shelf, recorder, mic, macros }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        docks = try c.decodeIfPresent(Bool.self, forKey: .docks) ?? true
        system = try c.decodeIfPresent(Bool.self, forKey: .system) ?? true
        clipboard = try c.decodeIfPresent(Bool.self, forKey: .clipboard) ?? true
        // Früher Teil der Zwischenablage: ohne eigenen Wert so wie die Zwischenablage (nichts springt beim Update an)
        shelf = try c.decodeIfPresent(Bool.self, forKey: .shelf) ?? clipboard
        recorder = try c.decodeIfPresent(Bool.self, forKey: .recorder) ?? false
        mic = try c.decodeIfPresent(Bool.self, forKey: .mic) ?? false
        macros = try c.decodeIfPresent(Bool.self, forKey: .macros) ?? false
    }
}

// MARK: - Bildschirmaufnahme

struct RecorderConfig: Codable, Equatable {
    enum FrameColor: String, Codable, CaseIterable { case neon, gold }
    /// `audio` = nur Ton (Mikrofon und Systemton, ohne Bild) → `.m4a`
    enum Mode: String, Codable, CaseIterable {
        case area, window, screen, audio, iphone
        /// Wird auf dem Mac etwas markiert? (Nicht bei „Nur Ton“ und „iPhone“)
        var picksOnScreen: Bool { self == .area || self == .window || self == .screen }
    }

    var hotKey: HotKeyCombo? = HotKeyCombo(keyCode: kVK_ANSI_R, modifiers: controlKey | optionKey, keyLabel: "R")
    var microphone = true
    var microphoneID: String? = nil        // nil = Standard-Mikrofon von macOS
    var systemAudio = true
    var pointerHex = "#FFD60A"             // Farbe des Zeigepunkts im Editor (zuletzt gewählt)
    var frameColor: FrameColor = .neon
    var maxMinutes: Int = 60               // 0 = ohne Grenze
    var keepAwake = true
    var countdown = true
    var openEditor = true                  // nach der Aufnahme Fenster zum Bearbeiten/Exportieren (sonst gleich sichern)
    var folder: String? = nil              // nil = Ordner der Bildschirmfotos
    var mode: Mode = .area
    var lastArea: CGRect? = nil            // zuletzt gewählter Bereich (Bildschirmkoordinaten)

    init() {}

    enum CodingKeys: String, CodingKey {
        case hotKey, microphone, microphoneID, systemAudio, pointerHex, frameColor,
             maxMinutes, keepAwake, countdown, openEditor, folder, mode, lastArea
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecorderConfig()
        hotKey = c.contains(.hotKey) ? try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey) : d.hotKey
        microphone = (try? c.decodeIfPresent(Bool.self, forKey: .microphone)) ?? d.microphone
        microphoneID = try? c.decodeIfPresent(String.self, forKey: .microphoneID)
        systemAudio = (try? c.decodeIfPresent(Bool.self, forKey: .systemAudio)) ?? d.systemAudio
        pointerHex = (try? c.decodeIfPresent(String.self, forKey: .pointerHex)) ?? d.pointerHex
        frameColor = (try? c.decodeIfPresent(FrameColor.self, forKey: .frameColor)) ?? d.frameColor
        maxMinutes = (try? c.decodeIfPresent(Int.self, forKey: .maxMinutes)) ?? d.maxMinutes
        keepAwake = (try? c.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? d.keepAwake
        countdown = (try? c.decodeIfPresent(Bool.self, forKey: .countdown)) ?? d.countdown
        openEditor = (try? c.decodeIfPresent(Bool.self, forKey: .openEditor)) ?? d.openEditor
        folder = try? c.decodeIfPresent(String.self, forKey: .folder)
        mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? d.mode
        lastArea = try? c.decodeIfPresent(CGRect.self, forKey: .lastArea)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hotKey, forKey: .hotKey)          // nil bewusst speichern (Kürzel entfernt)
        try c.encode(microphone, forKey: .microphone)
        try c.encodeIfPresent(microphoneID, forKey: .microphoneID)
        try c.encode(systemAudio, forKey: .systemAudio)
        try c.encode(pointerHex, forKey: .pointerHex)
        try c.encode(frameColor, forKey: .frameColor)
        try c.encode(maxMinutes, forKey: .maxMinutes)
        try c.encode(keepAwake, forKey: .keepAwake)
        try c.encode(countdown, forKey: .countdown)
        try c.encode(openEditor, forKey: .openEditor)
        try c.encodeIfPresent(folder, forKey: .folder)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(lastArea, forKey: .lastArea)
    }
}

// MARK: - Zwischenablage (Einstellungen; Inhalte liegen in clipboard.json)

/// Tastenkürzel, das zu einer App springt: Mauszeiger auf ihr Fenster, App nach vorn – das Fenster bleibt, wo es ist
struct AppJump: Codable, Identifiable, Equatable {
    var id = UUID()
    var bundleID: String
    var name: String
    var hotKey: HotKeyCombo?

    init(bundleID: String, name: String, hotKey: HotKeyCombo? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.hotKey = hotKey
    }

    enum CodingKeys: String, CodingKey { case id, bundleID, name, hotKey }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? bundleID
        hotKey = try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey)
    }
}

/// Ablage für Dateien: Dateien beim Ziehen kurz parken und später woanders hinziehen
struct ShelfConfig: Codable, Equatable {
    enum Position: String, Codable, CaseIterable { case menuBar, mouse }
    /// Was beim Herausziehen in einen Ordner passiert
    enum DragOut: String, Codable, CaseIterable { case move, copy, system }
    /// Anzeige in der Menüleiste, solange Dateien in der Ablage liegen
    enum Indicator: String, Codable, CaseIterable { case dot, icon, none }
    var shake: Bool = true                 // Schütteln der Maus beim Ziehen öffnet die Ablage
    var position: Position = .menuBar      // unter dem Menüleistensymbol oder an der Maus
    var removeAfterDrop: Bool = true       // von einer anderen App angenommene Dateien verlassen die Ablage
    var closeAfterDrop: Bool = false       // Ablage schließt, sobald ein Ziel die Dateien annimmt
    var clearOnClose: Bool = false         // Schließen-Taste leert die Ablage
    var dragOut: DragOut = .move           // in Ordner: verschieben (⌥ kopiert), kopieren (⌘ verschiebt) oder wie im Finder
    var hotKey: HotKeyCombo? = HotKeyCombo(keyCode: kVK_ANSI_A, modifiers: controlKey | optionKey, keyLabel: "A")
    var indicator: Indicator = .dot        // orangener Punkt am Nimble-Symbol, eigenes Symbol (Klick öffnet/schließt) oder nichts

    init() {}

    enum CodingKeys: String, CodingKey {
        case shake, position, removeAfterDrop, closeAfterDrop, clearOnClose, dragOut, hotKey, indicator
        case statusIcon   // bis 0.42: eigenes Symbol ja/nein
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shake, forKey: .shake)
        try c.encode(position, forKey: .position)
        try c.encode(removeAfterDrop, forKey: .removeAfterDrop)
        try c.encode(closeAfterDrop, forKey: .closeAfterDrop)
        try c.encode(clearOnClose, forKey: .clearOnClose)
        try c.encode(dragOut, forKey: .dragOut)
        try c.encode(hotKey, forKey: .hotKey)          // nil bewusst speichern (Kürzel entfernt)
        try c.encode(indicator, forKey: .indicator)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShelfConfig()
        shake = try c.decodeIfPresent(Bool.self, forKey: .shake) ?? d.shake
        position = (try? c.decodeIfPresent(Position.self, forKey: .position)) ?? d.position
        removeAfterDrop = try c.decodeIfPresent(Bool.self, forKey: .removeAfterDrop) ?? d.removeAfterDrop
        closeAfterDrop = try c.decodeIfPresent(Bool.self, forKey: .closeAfterDrop) ?? d.closeAfterDrop
        clearOnClose = try c.decodeIfPresent(Bool.self, forKey: .clearOnClose) ?? d.clearOnClose
        dragOut = (try? c.decodeIfPresent(DragOut.self, forKey: .dragOut)) ?? d.dragOut
        hotKey = c.contains(.hotKey) ? try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey) : d.hotKey
        if let i = try? c.decodeIfPresent(Indicator.self, forKey: .indicator) {
            indicator = i
        } else {
            // 0.42 hatte nur „eigenes Symbol“ an/aus: aus bleibt aus, sonst der neue Punkt
            indicator = (try c.decodeIfPresent(Bool.self, forKey: .statusIcon)) == false ? .none : d.indicator
        }
    }
}

/// Bildschirmfotos: eigene Aufnahme mit Bearbeitung und Übernahme der macOS-Bildschirmfotos
struct ScreenshotConfig: Codable, Equatable {
    var hotKey: HotKeyCombo? = HotKeyCombo(keyCode: kVK_ANSI_2, modifiers: cmdKey | shiftKey, keyLabel: "2")
    var openEditor: Bool = true            // nach der Aufnahme im Bearbeitungsfenster öffnen
    var parkSystemScreenshots: Bool = true // Bildschirmfotos von macOS (⌘⇧3/4/5) in die Zwischenablage übernehmen
    var freeze: Bool = true                // Bildschirm beim Auswählen einfrieren (Standbild, dann Bereich wählen)

    init() {}

    enum CodingKeys: String, CodingKey { case hotKey, openEditor, parkSystemScreenshots, freeze }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScreenshotConfig()
        hotKey = c.contains(.hotKey) ? try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey) : d.hotKey
        openEditor = try c.decodeIfPresent(Bool.self, forKey: .openEditor) ?? d.openEditor
        parkSystemScreenshots = try c.decodeIfPresent(Bool.self, forKey: .parkSystemScreenshots) ?? d.parkSystemScreenshots
        freeze = try c.decodeIfPresent(Bool.self, forKey: .freeze) ?? d.freeze
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hotKey, forKey: .hotKey)          // nil bewusst speichern (Kürzel entfernt)
        try c.encode(openEditor, forKey: .openEditor)
        try c.encode(parkSystemScreenshots, forKey: .parkSystemScreenshots)
        try c.encode(freeze, forKey: .freeze)
    }
}

struct ClipboardConfig: Codable {
    var hotKey: HotKeyCombo? = HotKeyCombo(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey, keyLabel: "V")
    var doubleTapKey: String? = "ctrl"     // Taste zweimal kurz tippen öffnet das Fenster (nil = aus)
    var pasteDirectly: Bool = true         // ausgewählten Eintrag gleich einfügen (sonst nur kopieren)
    var historyLimit: Double = 200
    var keepImages: Bool = true
    var expandAbbreviations: Bool = true   // #kürzel in jeder App ersetzen
    var textRetentionDays: Double = 7      // Texte so lange behalten
    var imageRetentionHours: Double = 24   // Bilder so lange behalten
    var pinPages: Int = 5                  // Seiten der Pinnwand (5 oder 10)
    var appJumps: [AppJump] = []           // Kürzel, die zu einer App springen
    var shortcutTile: Bool = false         // Spalte „Kürzel“ als Kachel am Bildschirmrand
    var tileX: Double?                     // Position der Kachel (linke obere Ecke)
    var tileY: Double?
    var fontScale: Double = 1.0            // Schriftgröße im Fenster und in der Kachel (0,8 … 1,6)
    var shelf = ShelfConfig()              // Ablage für Dateien
    var screenshot = ScreenshotConfig()    // Bildschirmfotos
    var finderCut: Bool = true             // im Finder ⌘X ausschneiden, ⌘V verschiebt
    var excludedApps: [String] = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.keychainaccess", "com.apple.Passwords"
    ]

    init() {}

    enum CodingKeys: String, CodingKey { case hotKey, doubleTapKey, controlTap, pasteDirectly, historyLimit, keepImages, expandAbbreviations, textRetentionDays, imageRetentionHours, excludedApps, pinPages, appJumps, shortcutTile, tileX, tileY, fontScale, shelf, screenshot, finderCut }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClipboardConfig()
        if c.contains(.hotKey) {
            hotKey = try c.decodeIfPresent(HotKeyCombo.self, forKey: .hotKey)
        } else {
            hotKey = d.hotKey
        }
        if c.contains(.doubleTapKey) {
            doubleTapKey = try c.decodeIfPresent(String.self, forKey: .doubleTapKey)
                .flatMap { DoubleTapDetector.choices.contains($0) ? $0 : d.doubleTapKey }
        } else if let old = try c.decodeIfPresent(Bool.self, forKey: .controlTap) {
            // bis 1.7: STRG antippen – wer das an hatte, bekommt Strg doppelt tippen
            doubleTapKey = old ? d.doubleTapKey : nil
        } else {
            doubleTapKey = d.doubleTapKey
        }
        pasteDirectly = try c.decodeIfPresent(Bool.self, forKey: .pasteDirectly) ?? d.pasteDirectly
        historyLimit = try c.decodeIfPresent(Double.self, forKey: .historyLimit) ?? d.historyLimit
        keepImages = try c.decodeIfPresent(Bool.self, forKey: .keepImages) ?? d.keepImages
        expandAbbreviations = try c.decodeIfPresent(Bool.self, forKey: .expandAbbreviations) ?? d.expandAbbreviations
        textRetentionDays = try c.decodeIfPresent(Double.self, forKey: .textRetentionDays) ?? d.textRetentionDays
        imageRetentionHours = try c.decodeIfPresent(Double.self, forKey: .imageRetentionHours) ?? d.imageRetentionHours
        excludedApps = try c.decodeIfPresent([String].self, forKey: .excludedApps) ?? d.excludedApps
        pinPages = try c.decodeIfPresent(Int.self, forKey: .pinPages) ?? d.pinPages
        appJumps = try c.decodeIfPresent([AppJump].self, forKey: .appJumps) ?? []
        shortcutTile = try c.decodeIfPresent(Bool.self, forKey: .shortcutTile) ?? false
        tileX = try c.decodeIfPresent(Double.self, forKey: .tileX)
        tileY = try c.decodeIfPresent(Double.self, forKey: .tileY)
        fontScale = min(max(try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0, 0.8), 1.6)
        shelf = (try? c.decodeIfPresent(ShelfConfig.self, forKey: .shelf)) ?? ShelfConfig()
        screenshot = (try? c.decodeIfPresent(ScreenshotConfig.self, forKey: .screenshot)) ?? ScreenshotConfig()
        finderCut = try c.decodeIfPresent(Bool.self, forKey: .finderCut) ?? d.finderCut
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hotKey, forKey: .hotKey)          // nil bewusst speichern
        try c.encode(doubleTapKey, forKey: .doubleTapKey)   // nil bewusst speichern (aus)
        try c.encode(pasteDirectly, forKey: .pasteDirectly)
        try c.encode(historyLimit, forKey: .historyLimit)
        try c.encode(keepImages, forKey: .keepImages)
        try c.encode(expandAbbreviations, forKey: .expandAbbreviations)
        try c.encode(textRetentionDays, forKey: .textRetentionDays)
        try c.encode(imageRetentionHours, forKey: .imageRetentionHours)
        try c.encode(excludedApps, forKey: .excludedApps)
        try c.encode(pinPages, forKey: .pinPages)
        try c.encode(appJumps, forKey: .appJumps)
        try c.encode(shortcutTile, forKey: .shortcutTile)
        try c.encodeIfPresent(tileX, forKey: .tileX)
        try c.encode(fontScale, forKey: .fontScale)
        try c.encode(shelf, forKey: .shelf)
        try c.encode(screenshot, forKey: .screenshot)
        try c.encode(finderCut, forKey: .finderCut)
        try c.encodeIfPresent(tileY, forKey: .tileY)
    }
}

struct AppConfig: Codable {
    var version: Int = 4
    var docks: [DockConfig] = []
    var toggleAllHotKey: HotKeyCombo? = HotKeyCombo.toggleAllDefault
    var globalStyle = DockStyle()
    var showBadges: Bool = true
    var stats = StatsConfig()
    var loginItemOffered = false
    var modules = ModulesConfig()
    var setupDone = false
    var clipboard = ClipboardConfig()
    /// Docks gesperrt (Standard): Ziehen bewegt das ganze Dock; Symbole lassen sich nicht ziehen, entfernen oder
    /// hinzufügen; Ordner nehmen weiter Dateien auf. Zum Umordnen kurz entsperren („Symbole anordnen“).
    var docksLocked = true
    var recorder = RecorderConfig()
    /// Lage, Sichtbarkeit und Ebene der Docks je Bildschirm-Aufbau (Schlüssel: `ScreenSetup.key`)
    var screenLayouts: [String: ScreenLayout] = [:]
    /// Beim An- und Abstecken von Bildschirmen die passende Anordnung laden
    var layoutPerScreen = true
    /// Kürzel für das Mikrofon-Menü (Modul „Mikrofon“)
    var micHotKey: HotKeyCombo? = HotKeyCombo.micDefault
    /// Makros (Modul „Makros“, `Macros.swift`)
    var macros: [Macro] = []

    init(docks: [DockConfig] = []) {
        self.docks = docks
    }

    enum CodingKeys: String, CodingKey { case version, docks, toggleAllHotKey, globalStyle, showBadges, stats, loginItemOffered, modules, setupDone, clipboard, docksLocked, recorder, screenLayouts, layoutPerScreen, micHotKey, macros }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        docks = try c.decodeIfPresent([DockConfig].self, forKey: .docks) ?? []
        globalStyle = try c.decodeIfPresent(DockStyle.self, forKey: .globalStyle) ?? DockStyle()
        showBadges = try c.decodeIfPresent(Bool.self, forKey: .showBadges) ?? true
        stats = try c.decodeIfPresent(StatsConfig.self, forKey: .stats) ?? StatsConfig()
        loginItemOffered = try c.decodeIfPresent(Bool.self, forKey: .loginItemOffered) ?? false
        modules = try c.decodeIfPresent(ModulesConfig.self, forKey: .modules) ?? ModulesConfig()
        setupDone = try c.decodeIfPresent(Bool.self, forKey: .setupDone) ?? false
        clipboard = try c.decodeIfPresent(ClipboardConfig.self, forKey: .clipboard) ?? ClipboardConfig()
        docksLocked = try c.decodeIfPresent(Bool.self, forKey: .docksLocked) ?? true
        recorder = (try? c.decodeIfPresent(RecorderConfig.self, forKey: .recorder)) ?? RecorderConfig()
        screenLayouts = (try? c.decodeIfPresent([String: ScreenLayout].self, forKey: .screenLayouts)) ?? [:]
        layoutPerScreen = try c.decodeIfPresent(Bool.self, forKey: .layoutPerScreen) ?? true
        macros = (try? c.decodeIfPresent([Macro].self, forKey: .macros)) ?? []
        if c.contains(.toggleAllHotKey) {
            toggleAllHotKey = try c.decodeIfPresent(HotKeyCombo.self, forKey: .toggleAllHotKey)
        } else {
            toggleAllHotKey = HotKeyCombo.toggleAllDefault
        }
        micHotKey = c.contains(.micHotKey) ? try c.decodeIfPresent(HotKeyCombo.self, forKey: .micHotKey) : HotKeyCombo.micDefault
    }

    // nil bewusst als null speichern, damit ein gelöschtes Kürzel gelöscht bleibt
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(docks, forKey: .docks)
        try c.encode(toggleAllHotKey, forKey: .toggleAllHotKey)
        try c.encode(globalStyle, forKey: .globalStyle)
        try c.encode(showBadges, forKey: .showBadges)
        try c.encode(stats, forKey: .stats)
        try c.encode(loginItemOffered, forKey: .loginItemOffered)
        try c.encode(modules, forKey: .modules)
        try c.encode(setupDone, forKey: .setupDone)
        try c.encode(docksLocked, forKey: .docksLocked)
        try c.encode(clipboard, forKey: .clipboard)
        try c.encode(recorder, forKey: .recorder)
        try c.encode(screenLayouts, forKey: .screenLayouts)
        try c.encode(layoutPerScreen, forKey: .layoutPerScreen)
        try c.encode(micHotKey, forKey: .micHotKey)
        try c.encode(macros, forKey: .macros)
    }
}

// MARK: - Anordnung je Bildschirm-Aufbau

/// Wo ein festes Dock in einem Bildschirm-Aufbau liegt
struct DockPlacement: Codable, Equatable {
    var originX: Double?
    var originY: Double?
    var visible: Bool
    var level: DockLevel
}

/// Ein Bildschirm des Aufbaus (sichtbarer Bereich), damit sich Lagen auf einen anderen Aufbau übertragen lassen
struct ScreenArea: Codable, Equatable {
    var key: String
    var x: Double, y: Double, width: Double, height: Double
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Anordnung aller festen Docks für einen Bildschirm-Aufbau, z. B. „Nur Laptop“ oder „Laptop + LG UltraWide“
struct ScreenLayout: Codable, Equatable {
    var name: String
    var screens: [ScreenArea]
    /// Dock-ID (uuidString) → Lage
    var docks: [String: DockPlacement]
}
