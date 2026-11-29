// Zeichnet das Nimble-Symbol: drei Punkte, die in einem Bogen aufsteigen – wie ein leichter Sprung.
// Aufruf: swift Icon/make_icon.swift <Zielordner>   → AppIcon.png (1024) + AppIcon.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Icon")

/// Punkte im 1024er-Raster (y nach oben): Mittelpunkt, Radius, Deckkraft
let dots: [(x: CGFloat, y: CGFloat, r: CGFloat, a: CGFloat)] = [
    (295, 360, 52, 0.38),
    (477, 440, 72, 0.68),
    (681, 616, 100, 1.0),
]

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)

    // Fläche: dunkles Graphit, ganz leichter Verlauf, feiner Lichtrand oben
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor(white: 0.13, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(white: 0.22, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))!
        .draw(in: shape, angle: -90)
    NSColor(white: 1, alpha: 0.10).setStroke()
    let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
    rim.lineWidth = 3
    rim.stroke()

    // Drei Punkte
    for d in dots {
        NSColor(white: 0.96, alpha: d.a).setFill()
        NSBezierPath(ovalIn: NSRect(x: d.x - d.r, y: d.y - d.r, width: d.r * 2, height: d.r * 2)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(_ rep: NSBitmapImageRep, _ url: URL) {
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

write(render(1024), out.appendingPathComponent("AppIcon.png"))
let set = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    write(render(size), set.appendingPathComponent("icon_\(size)x\(size).png"))
    write(render(size * 2), set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("Symbol geschrieben nach \(out.path)")
