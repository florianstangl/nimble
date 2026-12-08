import AppKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - Modell

enum EditTool: String, CaseIterable {
    case rect, ellipse, line, arrow, pen, eraser, pixelate, text

    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .eraser: return "eraser"
        case .pixelate: return "checkerboard.rectangle"
        case .text: return "textformat"
        }
    }

    var title: String {
        switch self {
        case .rect: return "Rechteck (R)"
        case .ellipse: return "Ellipse (O)"
        case .line: return "Linie (L)"
        case .arrow: return "Pfeil (A)"
        case .pen: return "Stift (S) – breit und durchscheinend wird er zum Textmarker"
        case .eraser: return "Radiergummi (E) – radiert Markierungen ganz oder nur teilweise weg, das Bild bleibt"
        case .pixelate: return "Verpixeln (P)"
        case .text: return "Text (T)"
        }
    }

    var key: String {
        switch self {
        case .rect: return "r"
        case .ellipse: return "o"
        case .line: return "l"
        case .arrow: return "a"
        case .pen: return "s"
        case .eraser: return "e"
        case .pixelate: return "p"
        case .text: return "t"
        }
    }

    /// Hat das Werkzeug ein Menü mit Stärke und Deckkraft (kleiner Pfeil am Knopf)?
    var hasStyle: Bool { self != .pixelate }
    var isFreehand: Bool { self == .pen || self == .eraser }

    /// Stärke in Fensterpunkten, je Stufe (Text: Schriftgröße, Radiergummi: Durchmesser)
    var sizes: [CGFloat] {
        switch self {
        case .text: return [12, 16, 24, 36, 54]
        case .eraser: return [10, 20, 34, 56, 90]
        default: return [2, 3, 6, 10, 22]
        }
    }

    var sizeNames: [String] {
        switch self {
        case .text, .eraser: return ["Sehr klein", "Klein", "Mittel", "Groß", "Sehr groß"]
        default: return ["Fein", "Dünn", "Mittel", "Dick", "Breit"]
        }
    }

    var sizeHeader: String {
        switch self {
        case .text: return "Schriftgröße"
        case .eraser: return "Größe"
        default: return "Stärke"
        }
    }

    var opacityHeader: String { self == .eraser ? "Radiert" : "Deckkraft" }
}

/// Stärke-Stufe (0 … 4) und Deckkraft. Gilt wie die Farbe für alle Zeichenwerkzeuge gemeinsam (Stufe 3 ist beim
/// Rechteck, Stift und Text jeweils „Mittel“); nur der Radiergummi hat eigene Werte, dort heißt Deckkraft „wie stark radiert“.
struct ToolStyle: Codable, Equatable {
    var level = 2
    var opacity: CGFloat = 1

    static let opacities: [CGFloat] = [1, 0.8, 0.6, 0.4, 0.2]

    /// Welche Werkzeuge sich die Werte teilen: alle außer dem Radiergummi
    static func group(_ tool: EditTool) -> EditTool { tool == .eraser ? .eraser : .pen }

    private static func key(_ tool: EditTool) -> String { group(tool) == .eraser ? "editor.style.eraser" : "editor.style.shared" }

    static func load(_ tool: EditTool) -> ToolStyle {
        guard let data = UserDefaults.standard.data(forKey: key(tool)),
              var style = try? JSONDecoder().decode(ToolStyle.self, from: data) else { return ToolStyle() }
        style.level = min(max(style.level, 0), tool.sizes.count - 1)
        style.opacity = min(max(style.opacity, 0.05), 1)
        return style
    }

    func save(_ tool: EditTool) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(tool)) }
    }
}

/// Eine Markierung im Bild. Alle Werte in Bildpixeln, Ursprung unten links.
struct Mark {
    var tool: EditTool
    var a: CGPoint
    var b: CGPoint
    var points: [CGPoint] = []
    var color: NSColor
    var width: CGFloat
    var opacity: CGFloat = 1
    var text = ""
    var fontSize: CGFloat = 0

    var rect: CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var isMeaningful: Bool {
        switch tool {
        case .pen, .eraser: return !points.isEmpty
        case .text: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return hypot(a.x - b.x, a.y - b.y) > 3
        }
    }
}

// MARK: - Zeichnen (Bildschirm und Export)

@MainActor
enum MarkRenderer {
    /// Zeichnet die Markierungen im aktuellen Grafikkontext (Koordinaten = Bildpixel).
    /// Alle Markierungen liegen auf einer eigenen Ebene über dem Bild: Der Radiergummi nimmt dort
    /// Farbe weg (ganz oder teilweise) und lässt das Bild darunter unberührt.
    static func draw(_ marks: [Mark], pixelated: CGImage?, imageSize: CGSize) {
        guard !marks.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        for mark in marks {
            if mark.tool == .eraser {
                erase(mark, in: ctx)
            } else if mark.opacity < 1 {
                // eigene Ebene: Überlappungen innerhalb einer Markierung (Pfeilspitze, Kontur) bleiben gleich hell
                ctx.saveGState()
                ctx.setAlpha(mark.opacity)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                draw(mark, pixelated: pixelated, imageSize: imageSize)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            } else {
                draw(mark, pixelated: pixelated, imageSize: imageSize)
            }
        }
        ctx.endTransparencyLayer()
    }

    private static func freehandPath(_ m: Mark) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: m.points[0])
        if m.points.count == 1 { path.line(to: m.points[0]) }      // Klick ohne Ziehen = Punkt
        for p in m.points.dropFirst() { path.line(to: p) }
        path.lineWidth = m.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    private static func erase(_ m: Mark, in ctx: CGContext) {
        guard !m.points.isEmpty else { return }
        ctx.saveGState()
        ctx.setBlendMode(.destinationOut)
        NSColor.black.withAlphaComponent(m.opacity).setStroke()
        freehandPath(m).stroke()
        ctx.restoreGState()
    }

    static func draw(_ m: Mark, pixelated: CGImage?, imageSize: CGSize) {
        switch m.tool {
        case .rect, .ellipse:
            let path = m.tool == .rect ? NSBezierPath(rect: m.rect) : NSBezierPath(ovalIn: m.rect)
            path.lineWidth = m.width
            path.lineJoinStyle = .round
            m.color.setStroke()
            path.stroke()
        case .line:
            let path = NSBezierPath()
            path.move(to: m.a)
            path.line(to: m.b)
            path.lineWidth = m.width
            path.lineCapStyle = .round
            m.color.setStroke()
            path.stroke()
        case .arrow:
            drawArrow(m)
        case .pen:
            guard !m.points.isEmpty else { return }
            m.color.setStroke()
            freehandPath(m).stroke()
        case .eraser:
            break   // wirkt nur auf der Ebene der Markierungen (siehe oben)
        case .pixelate:
            guard let pixelated, let ctx = NSGraphicsContext.current?.cgContext else {
                // Vorschau beim Ziehen, solange das verpixelte Bild noch fehlt
                NSColor.gray.withAlphaComponent(0.5).setFill()
                m.rect.fill()
                return
            }
            ctx.saveGState()
            ctx.clip(to: m.rect)
            ctx.draw(pixelated, in: CGRect(origin: .zero, size: imageSize))
            ctx.restoreGState()
        case .text:
            let font = NSFont.systemFont(ofSize: m.fontSize, weight: .semibold)
            let outline = m.color.isDark ? NSColor.white : NSColor.black
            let base: [NSAttributedString.Key: Any] = [.font: font]
            let size = (m.text as NSString).size(withAttributes: base)
            let origin = CGPoint(x: m.a.x, y: m.a.y - size.height)
            // Erst eine weiche Kontur, dann die Schrift – bleibt auf jedem Hintergrund lesbar
            var stroke = base
            stroke[.foregroundColor] = outline
            stroke[.strokeColor] = outline.withAlphaComponent(0.85)
            stroke[.strokeWidth] = 14
            (m.text as NSString).draw(at: origin, withAttributes: stroke)
            var fill = base
            fill[.foregroundColor] = m.color
            (m.text as NSString).draw(at: origin, withAttributes: fill)
        }
    }

    private static func drawArrow(_ m: Mark) {
        let dx = m.b.x - m.a.x, dy = m.b.y - m.a.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        let angle = atan2(dy, dx)
        let head = min(max(m.width * 4.2, 12), length * 0.6)
        let spread: CGFloat = .pi / 7
        let base = CGPoint(x: m.b.x - cos(angle) * head * 0.8, y: m.b.y - sin(angle) * head * 0.8)
        m.color.set()
        let shaft = NSBezierPath()
        shaft.move(to: m.a)
        shaft.line(to: base)
        shaft.lineWidth = m.width
        shaft.lineCapStyle = .round
        shaft.stroke()
        let tip = NSBezierPath()
        tip.move(to: m.b)
        tip.line(to: CGPoint(x: m.b.x - cos(angle - spread) * head, y: m.b.y - sin(angle - spread) * head))
        tip.line(to: CGPoint(x: m.b.x - cos(angle + spread) * head, y: m.b.y - sin(angle + spread) * head))
        tip.close()
        tip.lineJoinStyle = .round
        tip.lineWidth = max(1, m.width * 0.4)
        tip.fill()
        tip.stroke()
    }

    /// Verpixelte Fassung des ganzen Bildes (für das Werkzeug „Verpixeln“)
    static func pixelate(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let scale = max(8, CGFloat(max(image.width, image.height)) / 70)
        let filter = CIFilter(name: "CIPixellate")
        filter?.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter?.setValue(scale, forKey: kCIInputScaleKey)
        filter?.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter?.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext().createCGImage(output, from: input.extent)
    }

    /// Rahmen-Hintergrund: eine Farbe = einfarbig, zwei = Verlauf
    static func drawBackdrop(in rect: CGRect, colors: [NSColor]) {
        if colors.count >= 2, let gradient = NSGradient(colors: colors) {
            gradient.draw(in: rect, angle: -60)
        } else {
            (colors.first ?? .white).setFill()
            rect.fill()
        }
    }

    /// Fertiges Bild: Original + Markierungen (+ Rahmen). Größe in Pixeln, DPI wie das Original.
    static func export(base: CGImage, marks: [Mark], pixelated: CGImage?, framed: Bool, backdrop: [NSColor],
                       padFactor: CGFloat = 0.07, pointsPerPixel: CGFloat) -> NSBitmapImageRep? {
        let w = base.width, h = base.height
        let size = CGSize(width: w, height: h)
        guard let flat = bitmap(width: w, height: h, draw: {
            NSGraphicsContext.current?.cgContext.draw(base, in: CGRect(origin: .zero, size: size))
            draw(marks, pixelated: pixelated, imageSize: size)
        }) else { return nil }
        var result = flat
        if framed, let flatImage = flat.cgImage {
            let pad = Int((CGFloat(max(w, h)) * padFactor).rounded())
            let ow = w + 2 * pad, oh = h + 2 * pad
            let pxPerPt = 1 / max(pointsPerPixel, 0.01)
            guard let framedRep = bitmap(width: ow, height: oh, draw: {
                drawBackdrop(in: CGRect(x: 0, y: 0, width: ow, height: oh), colors: backdrop)
                drawFramed(flatImage, in: CGRect(x: pad, y: pad, width: w, height: h), pxPerPt: pxPerPt)
            }) else { return nil }
            result = framedRep
        }
        result.size = NSSize(width: CGFloat(result.pixelsWide) * pointsPerPixel, height: CGFloat(result.pixelsHigh) * pointsPerPixel)
        return result
    }

    /// Bild mit runden Ecken und weichem Schatten (für den Rahmen)
    static func drawFramed(_ image: CGImage, in rect: CGRect, pxPerPt: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let radius = 10 * pxPerPt
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6 * pxPerPt), blur: 24 * pxPerPt,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    private static func bitmap(width: Int, height: Int, draw: () -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}

extension NSColor {
    /// Grob: dunkle Farbe → helle Kontur
    var isDark: Bool {
        guard let c = usingColorSpace(.sRGB) else { return true }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent < 0.55
    }
}

// MARK: - Rahmen-Hintergründe

@MainActor
enum EditorBackdrop {
    struct Preset {
        let name: String
        let hex: [String]
        var colors: [NSColor] { hex.compactMap { NSColor(hex: $0) } }
    }

    static let presets: [Preset] = [
        Preset(name: "Blau–Lila (Verlauf)", hex: ["#7AA2F7", "#B48EF0"]),
        Preset(name: "Sonnenuntergang (Verlauf)", hex: ["#FF9A62", "#F25C7A"]),
        Preset(name: "Mint (Verlauf)", hex: ["#5EE7C1", "#3B9DDB"]),
        Preset(name: "Hellgrau", hex: ["#E9ECEF"]),
        Preset(name: "Weiß", hex: ["#FFFFFF"]),
        Preset(name: "Dunkel", hex: ["#1F2329"]),
    ]

    static let padFactors: [CGFloat] = [0.035, 0.07, 0.12]

    static var saved: [NSColor] {
        get {
            let hex = UserDefaults.standard.stringArray(forKey: "editor.backdrop") ?? presets[0].hex
            let colors = hex.compactMap { NSColor(hex: $0) }
            return colors.isEmpty ? presets[0].colors : colors
        }
        set { UserDefaults.standard.set(newValue.map(\.hexString), forKey: "editor.backdrop") }
    }

    static var savedPadding: Int {
        get { UserDefaults.standard.object(forKey: "editor.padding") as? Int ?? 1 }
        set { UserDefaults.standard.set(newValue, forKey: "editor.padding") }
    }

    static func swatch(_ colors: [NSColor]) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            MarkRenderer.drawBackdrop(in: r, colors: colors)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.labelColor.withAlphaComponent(0.3).setStroke()
            path.stroke()
            return true
        }
    }
}

// MARK: - Zeichenfläche

@MainActor
final class EditorCanvas: NSView, NSTextFieldDelegate {
    let base: CGImage
    /// Punkte pro Bildpixel (Bildschirmfotos auf Retina: 0,5)
    let pointsPerPixel: CGFloat
    private(set) var marks: [Mark] = []
    private var redoStack: [Mark] = []
    private var current: Mark?
    private var pixelated: CGImage?
    private var textField: NSTextField?
    private var textAnchor: CGPoint = .zero

    var tool: EditTool = .arrow { didSet { endTextEditing(commit: true); window?.invalidateCursorRects(for: self) } }
    var color: NSColor = NSColor(hex: "#FF3B30") ?? .systemRed
    /// Stärke und Deckkraft (gespeichert, gelten für neue Markierungen): eine für alle Zeichenwerkzeuge, eine für den Radiergummi
    private var drawStyle = ToolStyle.load(.pen)
    private var eraserStyle = ToolStyle.load(.eraser)
    func style(for tool: EditTool) -> ToolStyle { ToolStyle.group(tool) == .eraser ? eraserStyle : drawStyle }
    var style: ToolStyle { style(for: tool) }

    func setStyle(_ style: ToolStyle, for tool: EditTool) {
        if ToolStyle.group(tool) == .eraser { eraserStyle = style } else { drawStyle = style }
        style.save(tool)
        if ToolStyle.group(tool) == ToolStyle.group(self.tool) { window?.invalidateCursorRects(for: self) }
        onChange?()
    }
    var framed = false { didSet { needsLayout = true; needsDisplay = true; onChange?() } }
    /// Hintergrund und Abstand des Rahmens (zuletzt gewählte Werte bleiben gespeichert)
    var backdrop: [NSColor] = EditorBackdrop.saved { didSet { EditorBackdrop.saved = backdrop; needsDisplay = true; onChange?() } }
    var paddingLevel: Int = EditorBackdrop.savedPadding {
        didSet { EditorBackdrop.savedPadding = paddingLevel; needsLayout = true; needsDisplay = true; onChange?() }
    }
    var padFactor: CGFloat { EditorBackdrop.padFactors[min(max(paddingLevel, 0), 2)] }
    var onChange: (() -> Void)?

    private var imageRect = CGRect.zero      // wo das Bild im Fenster steht
    private var outerRect = CGRect.zero      // mit Rahmen
    private var scale: CGFloat = 1           // Fensterpunkte pro Bildpixel

    init(image: CGImage, pointsPerPixel: CGFloat) {
        base = image
        self.pointsPerPixel = pointsPerPixel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    var imagePixelSize: CGSize { CGSize(width: base.width, height: base.height) }
    private var pxPerPt: CGFloat { 1 / max(pointsPerPixel, 0.01) }

    /// Stärke und Schriftgröße so, wie man sie im Fenster sieht (Punkte), umgerechnet in Bildpixel –
    /// sonst wären Striche auf großen, verkleinert angezeigten Bildern kaum zu sehen
    var strokeWidth: CGFloat { tool.sizes[style.level] / max(scale, 0.01) }
    var fontSize: CGFloat { EditTool.text.sizes[style(for: .text).level] / max(scale, 0.01) }

    var hasChanges: Bool { !marks.isEmpty || framed }

    // MARK: Anordnung

    override func layout() {
        super.layout()
        let w = CGFloat(base.width), h = CGFloat(base.height)
        let pad = framed ? (max(w, h) * padFactor).rounded() : 0
        let outer = CGSize(width: w + 2 * pad, height: h + 2 * pad)
        let avail = bounds.insetBy(dx: 16, dy: 16)
        // nie größer als 1:1 in Punkten
        scale = min(avail.width / outer.width, avail.height / outer.height, pointsPerPixel)
        let ow = outer.width * scale, oh = outer.height * scale
        outerRect = CGRect(x: bounds.midX - ow / 2, y: bounds.midY - oh / 2, width: ow, height: oh)
        imageRect = outerRect.insetBy(dx: pad * scale, dy: pad * scale)
        if let field = textField { placeTextField(field) }
    }

    private func toImage(_ p: CGPoint) -> CGPoint {
        let x = (p.x - imageRect.minX) / scale, y = (p.y - imageRect.minY) / scale
        return CGPoint(x: min(max(x, 0), CGFloat(base.width)), y: min(max(y, 0), CGFloat(base.height)))
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + p.x * scale, y: imageRect.minY + p.y * scale)
    }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if framed {
            MarkRenderer.drawBackdrop(in: outerRect, colors: backdrop)
            // Bild mit Markierungen als Ebene, damit die runden Ecken auch die Markierungen beschneiden
            NSGraphicsContext.saveGraphicsState()
            let radius = 10 * scale * pxPerPt
            ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale * pxPerPt), blur: 24 * scale * pxPerPt,
                          color: NSColor.black.withAlphaComponent(0.35).cgColor)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: imageRect, xRadius: radius, yRadius: radius).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: imageRect, xRadius: radius, yRadius: radius).addClip()
            drawContent(ctx)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawContent(ctx)
        }
    }

    private func drawContent(_ ctx: CGContext) {
        ctx.interpolationQuality = .high
        ctx.draw(base, in: imageRect)
        NSGraphicsContext.saveGraphicsState()
        ctx.translateBy(x: imageRect.minX, y: imageRect.minY)
        ctx.scaleBy(x: scale, y: scale)
        var all = marks
        if let current { all.append(current) }
        MarkRenderer.draw(all, pixelated: pixelated, imageSize: imagePixelSize)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch tool {
        case .text: cursor = .iBeam
        case .eraser: cursor = Self.circleCursor(diameter: tool.sizes[style.level])
        default: cursor = .crosshair
        }
        addCursorRect(imageRect, cursor: cursor)
    }

    /// Kreis in Größe des Radiergummis – man sieht, was er erfasst
    private static func circleCursor(diameter: CGFloat) -> NSCursor {
        let d = min(max(diameter, 8), 120), side = d + 4
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let circle = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
            circle.lineWidth = 2.5
            NSColor.black.withAlphaComponent(0.55).setStroke()
            circle.stroke()
            circle.lineWidth = 1.2
            NSColor.white.setStroke()
            circle.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }

    // MARK: Maus

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = toImage(convert(event.locationInWindow, from: nil))
        if tool == .text {
            endTextEditing(commit: true)
            beginTextEditing(at: p)
            return
        }
        if tool == .pixelate && pixelated == nil { pixelated = MarkRenderer.pixelate(base) }
        current = Mark(tool: tool, a: p, b: p, points: [p], color: color, width: strokeWidth, opacity: style.opacity)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var m = current else { return }
        var p = toImage(convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift) {
            let dx = p.x - m.a.x, dy = p.y - m.a.y
            switch m.tool {
            case .rect, .ellipse, .pixelate:
                // Quadrat / Kreis
                let s = max(abs(dx), abs(dy))
                p = CGPoint(x: m.a.x + (dx < 0 ? -s : s), y: m.a.y + (dy < 0 ? -s : s))
            case .line, .arrow:
                // auf 45°-Schritte einrasten
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                let len = hypot(dx, dy)
                p = CGPoint(x: m.a.x + cos(angle) * len, y: m.a.y + sin(angle) * len)
            default: break
            }
        }
        m.b = p
        if m.tool.isFreehand { m.points.append(p) }
        current = m
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let m = current else { return }
        current = nil
        if m.isMeaningful { add(m) }
        needsDisplay = true
    }

    private func add(_ m: Mark) {
        marks.append(m)
        redoStack.removeAll()
        onChange?()
        needsDisplay = true
    }

    func undo() {
        if textField != nil { endTextEditing(commit: false); return }
        guard let last = marks.popLast() else { NSSound.beep(); return }
        redoStack.append(last)
        onChange?()
        needsDisplay = true
    }

    func redo() {
        guard let m = redoStack.popLast() else { NSSound.beep(); return }
        marks.append(m)
        onChange?()
        needsDisplay = true
    }

    // MARK: Text

    private func beginTextEditing(at p: CGPoint) {
        textAnchor = p
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.75)
        field.focusRingType = .none
        field.textColor = color.withAlphaComponent(style(for: .text).opacity)
        field.font = .systemFont(ofSize: fontSize * scale, weight: .semibold)
        field.placeholderString = "Text"
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        addSubview(field)
        textField = field
        placeTextField(field)
        window?.makeFirstResponder(field)
    }

    private func placeTextField(_ field: NSTextField) {
        let top = toView(textAnchor)
        let h = ceil((field.font?.pointSize ?? 14) * 1.35)
        field.frame = NSRect(x: top.x - 2, y: top.y - h, width: max(160, bounds.maxX - top.x - 16), height: h)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { endTextEditing(commit: true); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { endTextEditing(commit: false); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endTextEditing(commit: true) }

    var isEditingText: Bool { textField != nil }

    func endTextEditing(commit: Bool) {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard commit else { return }
        let m = Mark(tool: .text, a: textAnchor, b: textAnchor, color: color, width: strokeWidth,
                     opacity: style(for: .text).opacity, text: text, fontSize: fontSize)
        if m.isMeaningful { add(m) }
    }

    // MARK: Ergebnis

    func render() -> NSBitmapImageRep? {
        endTextEditing(commit: true)
        let needsPixels = marks.contains { $0.tool == .pixelate }
        if needsPixels && pixelated == nil { pixelated = MarkRenderer.pixelate(base) }
        return MarkRenderer.export(base: base, marks: marks, pixelated: pixelated, framed: framed, backdrop: backdrop,
                                   padFactor: padFactor, pointsPerPixel: pointsPerPixel)
    }

    /// Wo das Bild (mit Rahmen) gerade auf dem Bildschirm steht – dort erscheint das angeheftete Bild
    func shownRectOnScreen() -> NSRect? {
        guard let window else { return nil }
        return window.convertToScreen(convert(framed ? outerRect : imageRect, to: nil))
    }
}

// MARK: - Werkzeugleiste

@MainActor
final class EditorToolButton: NSButton {
    private var handler: (() -> Void)?
    /// Werkzeug mit Einstellungen: kleiner Pfeil unten rechts; Klick auf den Pfeil oder Rechtsklick öffnet das Menü
    private var menuHandler: (() -> Void)?
    private var chevron: NSImageView?
    var isActive = false { didSet { updateLook() } }

    func setMenu(_ action: @escaping () -> Void) {
        menuHandler = action
        let v = NSImageView(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Einstellungen")?
            .withSymbolConfiguration(.init(pointSize: 6.5, weight: .bold)) ?? NSImage())
        v.frame = NSRect(x: 24, y: 2, width: 9, height: 7)
        v.imageScaling = .scaleProportionallyDown
        addSubview(v)
        chevron = v
        constraints.first { $0.firstAttribute == .width }?.constant = 36
        imageHugsTitle = false
        updateLook()
    }

    /// Klick rechts im Pfeil-Bereich öffnet das Menü statt das Werkzeug zu wählen
    private var clickedChevron: Bool {
        guard menuHandler != nil, let event = NSApp.currentEvent, event.window === window else { return false }
        return convert(event.locationInWindow, from: nil).x >= bounds.width - 12
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menuHandler { menuHandler() } else { super.rightMouseDown(with: event) }
    }

    override func layout() {
        super.layout()
        chevron?.frame.origin = NSPoint(x: bounds.width - 11, y: isFlipped ? bounds.height - 9 : 2)
    }

    convenience init(symbol: String, help: String, action: @escaping () -> Void) {
        self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)), help: help, action: action)
    }

    convenience init(image: NSImage?, help: String, action: @escaping () -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 30, height: 28))
        self.image = image
        imagePosition = .imageOnly
        isBordered = false
        toolTip = help
        handler = action
        target = self
        self.action = #selector(fire)
        wantsLayer = true
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 30).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        updateLook()
    }

    private func updateLook() {
        layer?.backgroundColor = isActive ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : NSColor.clear.cgColor
        contentTintColor = isActive ? .controlAccentColor : .labelColor
        chevron?.contentTintColor = isActive ? .controlAccentColor : .secondaryLabelColor
    }

    @objc private func fire() {
        if clickedChevron, let menuHandler { menuHandler() } else { handler?() }
    }
}

// MARK: - Fenster

@MainActor
final class ImageEditorWindow: NSWindow, NSWindowDelegate {
    private static var open: [ImageEditorWindow] = []

    let canvas: EditorCanvas
    private var toolButtons: [EditTool: EditorToolButton] = [:]
    private var frameButton: EditorToolButton?
    private enum ColorTarget { case stroke, backdrop }
    private var colorTarget = ColorTarget.stroke
    private var colorButton: NSButton?
    private var styleButton: NSButton?
    private let toast = NSTextField(labelWithString: "")
    private var toastTask: Task<Void, Never>?
    private let onDone: (NSBitmapImageRep) -> Void
    private var finished = false

    /// Öffnet ein Bild zum Bearbeiten. `onDone` bekommt das fertige Bild (OK oder ↩).
    @discardableResult
    static func open(image: NSImage, title: String = "Bild bearbeiten", onDone: @escaping (NSBitmapImageRep) -> Void) -> ImageEditorWindow? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), cg.width > 0 else { return nil }
        let ppp = image.size.width > 0 ? image.size.width / CGFloat(cg.width) : 1
        let window = ImageEditorWindow(image: cg, pointsPerPixel: ppp, title: title, onDone: onDone)
        open.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.canvas)
        return window
    }

    private init(image: CGImage, pointsPerPixel: CGFloat, title: String, onDone: @escaping (NSBitmapImageRep) -> Void) {
        canvas = EditorCanvas(image: image, pointsPerPixel: pointsPerPixel)
        self.onDone = onDone
        // Größe: Bild in Punkten + Leiste, höchstens 85 % des Bildschirms
        let vf = NSScreen.visibleFrameUnderMouse
        let imgW = CGFloat(image.width) * pointsPerPixel, imgH = CGFloat(image.height) * pointsPerPixel
        let w = min(max(imgW + 64, 760), vf.width * 0.85)
        let h = min(max(imgH + 120, 460), vf.height * 0.85)
        super.init(contentRect: NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        self.title = title
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        minSize = NSSize(width: 640, height: 360)
        delegate = self
        level = .floating
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        buildContent()
        canvas.onChange = { [weak self] in self?.updateButtons() }
        updateButtons()
    }

    private func buildContent() {
        let root = NSView()
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 10
        bar.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        bar.translatesAutoresizingMaskIntoConstraints = false

        func divider() -> NSView {
            let v = NSBox()
            v.boxType = .separator
            v.translatesAutoresizingMaskIntoConstraints = false
            v.heightAnchor.constraint(equalToConstant: 18).isActive = true
            return v
        }

        bar.addArrangedSubview(EditorToolButton(symbol: "xmark.circle.fill", help: "Verwerfen (esc)") { [weak self] in self?.cancel() })
        bar.addArrangedSubview(divider())
        for tool in EditTool.allCases {
            var help = tool.title
            if tool.hasStyle { help += "\nKlick auf ▾, erneuter Klick oder Rechtsklick: \(tool.sizeHeader) und \(tool.opacityHeader)" }
            let b = EditorToolButton(symbol: tool.symbol, help: help) { [weak self] in
                guard let self else { return }
                // Schon gewählt → zweiter Klick öffnet die Einstellungen
                if tool.hasStyle && self.canvas.tool == tool { self.showToolMenu(tool) } else { self.select(tool) }
            }
            if tool.hasStyle { b.setMenu { [weak self] in self?.select(tool); self?.showToolMenu(tool) } }
            toolButtons[tool] = b
            bar.addArrangedSubview(b)
        }
        let frame = EditorToolButton(symbol: "photo.artframe", help: "Rahmen: Hintergrund und Abstand wählen") { }
        frame.target = self
        frame.action = #selector(showFrameMenu(_:))
        frame.setMenu { [weak self, weak frame] in if let frame { self?.showFrameMenu(frame) } }
        frameButton = frame
        bar.addArrangedSubview(frame)
        bar.addArrangedSubview(divider())

        let color = NSButton(frame: NSRect(x: 0, y: 0, width: 30, height: 28))
        color.isBordered = false
        color.imagePosition = .imageOnly
        color.toolTip = "Farbe"
        color.target = self
        color.action = #selector(showStyleMenu(_:))
        color.translatesAutoresizingMaskIntoConstraints = false
        color.widthAnchor.constraint(equalToConstant: 30).isActive = true
        colorButton = color
        bar.addArrangedSubview(color)
        let width = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 28))
        width.isBordered = false
        width.imagePosition = .imageOnly
        width.toolTip = "Stärke und Deckkraft (Tasten 1–5) – gelten wie die Farbe für alle Werkzeuge"
        width.target = self
        width.action = #selector(showStyleButtonMenu(_:))
        width.translatesAutoresizingMaskIntoConstraints = false
        width.widthAnchor.constraint(equalToConstant: 34).isActive = true
        styleButton = width
        bar.addArrangedSubview(width)
        bar.addArrangedSubview(EditorToolButton(symbol: "arrow.uturn.backward", help: "Rückgängig (⌘Z)") { [weak self] in self?.canvas.undo() })
        bar.addArrangedSubview(divider())
        bar.addArrangedSubview(EditorToolButton(symbol: "text.viewfinder", help: "Text erkennen und kopieren") { [weak self] in self?.recognizeText() })
        bar.addArrangedSubview(EditorToolButton(symbol: "pin", help: "Anheften: Das Bild schwebt als kleines Fenster über allen anderen (z. B. zum Abtippen oder Vergleichen). Verschieben durch Ziehen, schließen mit × oder Doppelklick.") { [weak self] in self?.pin() })
        let share = EditorToolButton(symbol: "square.and.arrow.up", help: "Teilen") { }
        share.target = self
        share.action = #selector(shareImage(_:))
        bar.addArrangedSubview(share)
        let save = EditorToolButton(symbol: "square.and.arrow.down", help: "Sichern") { }
        save.target = self
        save.action = #selector(showSaveMenu(_:))
        bar.addArrangedSubview(save)
        bar.addArrangedSubview(divider())

        bar.addArrangedSubview(EditorToolButton(symbol: "questionmark.circle", help: "Anleitung") { Guide.open("editor") })
        let ok = NSButton(title: "OK", target: self, action: #selector(confirm))
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.toolTip = "Fertig: in die Zwischenablage (↩)"
        ok.font = .systemFont(ofSize: 13, weight: .bold)
        ok.bezelColor = .controlAccentColor
        bar.addArrangedSubview(ok)

        canvas.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(canvas)
        root.addSubview(bar)

        toast.font = .systemFont(ofSize: 12, weight: .medium)
        toast.textColor = .white
        toast.drawsBackground = true
        toast.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        toast.alignment = .center
        toast.isHidden = true
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 6
        toast.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toast)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            bar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            toast.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])
        contentView = root
    }

    private func select(_ tool: EditTool) {
        canvas.tool = tool
        updateButtons()
    }

    private func updateButtons() {
        for (tool, b) in toolButtons { b.isActive = tool == canvas.tool }
        frameButton?.isActive = canvas.framed
        colorButton?.image = Self.swatch(canvas.color, level: 1)
        let tool = styleTool
        styleButton?.image = Self.styleIcon(tool, style: canvas.style(for: tool), color: canvas.color)
    }

    /// Werkzeug, dessen Werte der Knopf neben der Farbe zeigt: das gewählte (Verpixeln hat keine → Zeichenwerte)
    private var styleTool: EditTool { canvas.tool.hasStyle ? canvas.tool : .pen }

    @objc private func showStyleButtonMenu(_ sender: NSButton) {
        toolMenu(styleTool).popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// Knopfbild: Strich in Farbe, Stärke und Deckkraft (Radiergummi: grauer Kreis in seiner Größe)
    private static func styleIcon(_ tool: EditTool, style: ToolStyle, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 26, height: 18), flipped: false) { r in
            let sizes = tool.sizes, t = (sizes[style.level] - sizes[0]) / max(sizes[sizes.count - 1] - sizes[0], 1)
            let ink = tool == .eraser ? NSColor.labelColor.withAlphaComponent(0.25 + 0.6 * style.opacity)
                                      : color.withAlphaComponent(style.opacity)
            ink.set()
            if tool == .eraser {
                let d = 5 + t * 11
                NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
            } else {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 4, y: r.midY))
                path.line(to: NSPoint(x: r.width - 4, y: r.midY))
                path.lineWidth = 1.5 + t * 9
                path.lineCapStyle = .round
                path.stroke()
            }
            return true
        }
    }

    private static func swatch(_ color: NSColor, level: Int) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let d: CGFloat = [10, 13, 16][level]
            let circle = NSBezierPath(ovalIn: NSRect(x: (r.width - d) / 2, y: (r.height - d) / 2, width: d, height: d))
            color.setFill()
            circle.fill()
            NSColor.labelColor.withAlphaComponent(0.35).setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
    }

    static let palette: [(String, String)] = [
        ("Rot", "#FF3B30"), ("Orange", "#FF9500"), ("Gelb", "#FFCC00"), ("Grün", "#34C759"),
        ("Blau", "#007AFF"), ("Lila", "#AF52DE"), ("Weiß", "#FFFFFF"), ("Schwarz", "#1C1C1E"),
    ]

    @objc private func showStyleMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (name, hex) in Self.palette {
            guard let c = NSColor(hex: hex) else { continue }
            let item = NSMenuItem(title: name, action: #selector(pickColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = hex
            item.image = Self.swatch(c, level: 1)
            if c.hexString == canvas.color.hexString { item.state = .on }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Andere Farbe …", action: #selector(pickOtherColor), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func pickColor(_ sender: NSMenuItem) {
        if let hex = sender.representedObject as? String, let c = NSColor(hex: hex) { canvas.color = c }
        updateButtons()
    }

    /// Stärke-Stufe des gewählten Werkzeugs (Tasten 1 … 5)
    private func setWidth(_ level: Int) {
        let tool = canvas.tool
        guard tool.hasStyle else { NSSound.beep(); return }
        var style = canvas.style
        style.level = min(max(level, 0), tool.sizes.count - 1)
        canvas.setStyle(style, for: tool)
        showToast("\(tool.sizeHeader): \(tool.sizeNames[style.level])")
    }

    // MARK: Einstellungen am Werkzeug

    /// Menü unter dem Werkzeug-Knopf: Stärke (bzw. Größe) und Deckkraft
    func showToolMenu(_ tool: EditTool) {
        guard let button = toolButtons[tool] else { return }
        let menu = toolMenu(tool)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    func toolMenu(_ tool: EditTool) -> NSMenu {
        let style = canvas.style(for: tool)
        let menu = NSMenu()
        menu.addItem(NSMenuItem.sectionHeader(title: tool.sizeHeader))
        for (i, name) in tool.sizeNames.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(pickSize(_:)), keyEquivalent: "\(i + 1)")
            item.keyEquivalentModifierMask = []
            item.target = self
            item.representedObject = tool.rawValue
            item.tag = i
            item.image = Self.sizeIcon(tool, level: i)
            item.state = style.level == i ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: tool.opacityHeader))
        for (i, value) in ToolStyle.opacities.enumerated() {
            let percent = "\(Int((value * 100).rounded())) %"
            let title: String
            if tool == .eraser {
                title = i == 0 ? "\(percent) – ganz weg" : (i == ToolStyle.opacities.count - 1 ? "\(percent) – nur ein Hauch" : percent)
            } else {
                title = i == 0 ? "\(percent) – deckend" : percent
            }
            let item = NSMenuItem(title: title, action: #selector(pickOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tool.rawValue
            item.tag = i
            item.image = Self.opacityIcon(tool == .eraser ? nil : canvas.color, value: value)
            item.state = abs(style.opacity - value) < 0.01 ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tool = EditTool(rawValue: raw) else { return }
        var style = canvas.style(for: tool)
        style.level = sender.tag
        canvas.setStyle(style, for: tool)
    }

    @objc private func pickOpacity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tool = EditTool(rawValue: raw) else { return }
        var style = canvas.style(for: tool)
        style.opacity = ToolStyle.opacities[sender.tag]
        canvas.setStyle(style, for: tool)
    }

    /// Strich bzw. Kreis in der Stärke der Stufe (relativ zu den anderen Stufen)
    private static func sizeIcon(_ tool: EditTool, level: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { r in
            let sizes = tool.sizes, t = (sizes[level] - sizes[0]) / max(sizes[sizes.count - 1] - sizes[0], 1)
            if tool == .eraser || tool == .text {
                let d = 4 + t * 10
                NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
            } else {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 3, y: r.midY))
                path.line(to: NSPoint(x: r.width - 3, y: r.midY))
                path.lineWidth = 1.2 + t * 9
                path.lineCapStyle = .round
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Feld in der Farbe mit der Deckkraft über einem Schachbrett (Radiergummi: grau)
    private static func opacityIcon(_ color: NSColor?, value: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 14), flipped: false) { r in
            let box = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            NSGraphicsContext.saveGraphicsState()
            box.addClip()
            NSColor.white.setFill(); r.fill()
            NSColor(white: 0.78, alpha: 1).setFill()
            for x in stride(from: 0, to: Int(r.width), by: 4) {
                for y in stride(from: 0, to: Int(r.height), by: 4) where (x / 4 + y / 4) % 2 == 0 {
                    NSRect(x: x, y: y, width: 4, height: 4).fill()
                }
            }
            (color ?? NSColor(white: 0.25, alpha: 1)).withAlphaComponent(value).setFill()
            r.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.labelColor.withAlphaComponent(0.3).setStroke()
            box.stroke()
            return true
        }
    }

    @objc private func pickOtherColor() {
        colorTarget = .stroke
        showColorPanel(canvas.color)
    }

    private func showColorPanel(_ color: NSColor) {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = color
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.level = .floating
        panel.orderFront(nil)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        switch colorTarget {
        case .stroke: canvas.color = sender.color
        case .backdrop:
            canvas.backdrop = [sender.color]
            canvas.framed = true
        }
        updateButtons()
    }

    // MARK: Rahmen

    @objc private func showFrameMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let off = NSMenuItem(title: "Ohne Rahmen", action: #selector(frameOff), keyEquivalent: "")
        off.target = self
        off.state = canvas.framed ? .off : .on
        menu.addItem(off)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Hintergrund"))
        let current = canvas.backdrop.map(\.hexString)
        for (i, preset) in EditorBackdrop.presets.enumerated() {
            let item = NSMenuItem(title: preset.name, action: #selector(pickBackdrop(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.image = EditorBackdrop.swatch(preset.colors)
            item.state = canvas.framed && preset.colors.map(\.hexString) == current ? .on : .off
            menu.addItem(item)
        }
        let custom = NSMenuItem(title: "Eigene Farbe …", action: #selector(pickBackdropColor), keyEquivalent: "")
        custom.target = self
        if canvas.backdrop.count == 1, !EditorBackdrop.presets.contains(where: { $0.colors.map(\.hexString) == current }) {
            custom.image = EditorBackdrop.swatch(canvas.backdrop)
            custom.state = canvas.framed ? .on : .off
        }
        menu.addItem(custom)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Abstand"))
        for (i, name) in ["Schmal", "Mittel", "Breit"].enumerated() {
            let item = NSMenuItem(title: name, action: #selector(pickPadding(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = canvas.paddingLevel == i ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func frameOff() {
        canvas.framed = false
        updateButtons()
    }

    @objc private func pickBackdrop(_ sender: NSMenuItem) {
        canvas.backdrop = EditorBackdrop.presets[sender.tag].colors
        canvas.framed = true
        updateButtons()
    }

    @objc private func pickBackdropColor() {
        colorTarget = .backdrop
        showColorPanel(canvas.backdrop.first ?? .white)
    }

    @objc private func pickPadding(_ sender: NSMenuItem) {
        canvas.paddingLevel = sender.tag
        canvas.framed = true
        updateButtons()
    }

    // MARK: Tasten

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if cmd && chars == "z" {
            event.modifierFlags.contains(.shift) ? canvas.redo() : canvas.undo()
            return
        }
        if cmd && chars == "c" { confirm(); return }
        if cmd && chars == "s" { saveAs(); return }
        if cmd && chars == "w" { cancel(); return }
        if event.keyCode == 53 { cancel(); return }                 // esc
        if event.keyCode == 51 || event.keyCode == 117 { canvas.undo(); return }   // ⌫ entfernt die letzte Markierung
        if !cmd, let tool = EditTool.allCases.first(where: { $0.key == chars }) { select(tool); return }
        if !cmd, let n = Int(chars), (1...5).contains(n) { setWidth(n - 1); return }
        super.keyDown(with: event)
    }

    // ⌘Z usw. kommen ohne Bearbeiten-Menü nicht als keyDown an, wenn ein Textfeld aktiv ist – dort reicht esc/↩
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if canvas.isEditingText { return super.performKeyEquivalent(with: event) }
        if event.modifierFlags.contains(.command) {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Aktionen

    @objc private func confirm() {
        guard let rep = canvas.render() else { NSSound.beep(); return }
        finished = true
        onDone(rep)
        close()
    }

    private func cancel() {
        if canvas.isEditingText { canvas.endTextEditing(commit: false); return }
        if canvas.hasChanges {
            let alert = NSAlert()
            alert.messageText = "Änderungen verwerfen?"
            alert.informativeText = "Das bearbeitete Bild wird nicht übernommen."
            alert.addButton(withTitle: "Verwerfen")
            alert.addButton(withTitle: "Abbrechen")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        finished = true
        close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if finished { return true }
        cancel()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }

    private func pngData() -> Data? { canvas.render()?.representation(using: .png, properties: [:]) }

    private func showToast(_ text: String) {
        toast.stringValue = "  \(text)  "
        toast.isHidden = false
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toast.isHidden = true
        }
    }

    private func recognizeText() {
        showToast("Text wird erkannt …")
        let image = canvas.base
        Task { [weak self] in
            let text = await TextRecognizer.recognize(image)
            guard let self else { return }
            if text.isEmpty {
                self.showToast("Kein Text gefunden")
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let lines = text.split(separator: "\n").count
                self.showToast(lines == 1 ? "Text kopiert (1 Zeile)" : "Text kopiert (\(lines) Zeilen)")
            }
        }
    }

    /// Bild als schwebendes Fenster genau dort anheften, wo es gerade zu sehen ist; der Editor schließt sich
    func pin() {
        guard let rep = canvas.render() else { return }
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        let rect = canvas.shownRectOnScreen()
        finished = true
        close()
        PinnedImageWindow.show(image, at: rect)
    }

    /// Fertiges Bild als Datei im Arbeitsordner (zum Teilen)
    private func tempFile() -> URL? {
        guard let data = pngData(), let job = try? ShelfWork.jobFolder() else { return nil }
        let url = job.appendingPathComponent(Self.fileName())
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    static func fileName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        return "Bildschirmfoto \(f.string(from: Date())).png"
    }

    @objc private func shareImage(_ sender: NSButton) {
        guard let url = tempFile() else { NSSound.beep(); return }
        NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    @objc private func showSaveMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, dir) in [("In „Downloads“ sichern", FileManager.SearchPathDirectory.downloadsDirectory),
                             ("Auf dem Schreibtisch sichern", .desktopDirectory)] {
            let item = NSMenuItem(title: title, action: #selector(saveQuick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = FileManager.default.urls(for: dir, in: .userDomainMask).first
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Sichern unter …", action: #selector(saveAsAction), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func saveQuick(_ sender: NSMenuItem) {
        guard let dir = sender.representedObject as? URL, let data = pngData() else { NSSound.beep(); return }
        let url = ShelfWork.unique(dir.appendingPathComponent(Self.fileName()))
        do {
            try data.write(to: url, options: .atomic)
            showToast("Gesichert: \(url.lastPathComponent)")
        } catch {
            NSSound.beep()
            showToast("Sichern hat nicht geklappt")
        }
    }

    @objc private func saveAsAction() { saveAs() }

    private func saveAs() {
        guard let data = pngData() else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = Self.fileName()
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do {
                    try data.write(to: url, options: .atomic)
                    self?.showToast("Gesichert: \(url.lastPathComponent)")
                } catch {
                    NSSound.beep()
                }
            }
        }
    }
}

// MARK: - Angeheftetes Bild

/// Bild als kleines Fenster, das über allem schwebt (zum Abschreiben, Vergleichen …)
@MainActor
final class PinnedImageWindow: NSPanel {
    private static var pinned: [PinnedImageWindow] = []
    private let image: NSImage

    static func show(_ image: NSImage, at rect: NSRect?) {
        let w = PinnedImageWindow(image: image)
        if let rect, rect.width > 20 {
            w.setFrame(rect, display: true)
        } else {
            w.center()
        }
        w.orderFrontRegardless()
        pinned.append(w)
    }

    private init(image: NSImage) {
        self.image = image
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        var size = image.size
        let factor = min(1, screen.width * 0.45 / max(size.width, 1), screen.height * 0.45 / max(size.height, 1))
        size = NSSize(width: size.width * factor, height: size.height * factor)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = size
        let view = PinnedImageView(frame: NSRect(origin: .zero, size: size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        view.autoresizingMask = [.width, .height]
        view.onClose = { [weak self] in self?.closePin() }
        view.onCopy = { [weak self] in
            guard let self else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([self.image])
        }
        view.toolTip = "Angeheftet · Ziehen verschiebt · Doppelklick oder × schließt · Rechtsklick für mehr"
        contentView = view
        // Sichtbarer Schließen-Knopf oben rechts
        let close = ShelfButton(symbol: "xmark.circle.fill", help: "Angeheftetes Bild schließen") { [weak self] in self?.closePin() }
        close.contentTintColor = .white
        close.wantsLayer = true
        close.layer?.shadowOpacity = 0.6
        close.layer?.shadowRadius = 2
        close.layer?.shadowOffset = .zero
        close.frame = NSRect(x: size.width - 24, y: size.height - 24, width: 18, height: 18)
        close.autoresizingMask = [.minXMargin, .minYMargin]
        view.addSubview(close)
    }

    override var canBecomeKey: Bool { true }

    func closePin() {
        orderOut(nil)
        Self.pinned.removeAll { $0 === self }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }
}

@MainActor
final class PinnedImageView: NSImageView {
    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onClose?(); return }
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copy = NSMenuItem(title: "Kopieren", action: #selector(copyImage), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)
        let close = NSMenuItem(title: "Schließen", action: #selector(closeWindow), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        return menu
    }

    @objc private func copyImage() { onCopy?() }
    @objc private func closeWindow() { onClose?() }
}
