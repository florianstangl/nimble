import AppKit
import CoreImage

/// Zeichnet ein App-Symbol als dicke Kachel, um die senkrechte Achse gedreht –
/// mit echter Perspektive und sichtbarer Seitenkante (für die Kleiderstange).
@MainActor
enum IconProjector {
    /// Dicke der Kachel im Verhältnis zur Kantenlänge
    static let depth: CGFloat = 0.17
    /// Anteil der eigentlichen Kachel am Bild (macOS-Symbole haben einen leeren Rand)
    static let content: CGFloat = 0.805

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    struct Projection {
        var front: [NSPoint]        // Bildecken: oben links, oben rechts, unten rechts, unten links (y nach unten)
        var side: [NSPoint]?        // sichtbare Seitenfläche
        var minX: CGFloat
        var maxX: CGFloat
    }

    nonisolated static func project(side s: CGFloat, degrees: CGFloat) -> Projection {
        let phi = degrees * .pi / 180
        let d = s * depth / 2
        let dist = s * 3.2
        func p(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> NSPoint {
            let xr = x * cos(phi) + z * sin(phi)
            let zr = -x * sin(phi) + z * cos(phi)
            let k = dist / (dist - zr)
            return NSPoint(x: xr * k, y: y * k)
        }
        let h = s / 2
        let front = [p(-h, -h, d), p(h, -h, d), p(h, h, d), p(-h, h, d)]
        // Seitenfläche an der Kante der eigentlichen Kachel, oben/unten etwas eingerückt (runde Ecken)
        let e = h * content, v = h * content * 0.86
        var sideFace: [NSPoint]?
        if phi < -0.01 {
            sideFace = [p(e, -v, d), p(e, -v, -d), p(e, v, -d), p(e, v, d)]
        } else if phi > 0.01 {
            sideFace = [p(-e, -v, -d), p(-e, -v, d), p(-e, v, d), p(-e, v, -d)]
        }
        // Breite: die Kachel selbst (ohne leeren Bildrand) plus Seitenfläche
        let tile = [p(-e, -v, d), p(e, -v, d), p(e, v, d), p(-e, v, d)]
        let xs = (tile + (sideFace ?? [])).map(\.x)
        return Projection(front: front, side: sideFace, minX: xs.min() ?? -h, maxX: xs.max() ?? h)
    }

    /// Sichtbare Breite der gedrehten Kachel
    nonisolated static func width(side: CGFloat, degrees: CGFloat) -> CGFloat {
        let p = project(side: side, degrees: degrees)
        return p.maxX - p.minX
    }

    /// Verzerrtes Vorderbild, gecacht pro ganzem Grad
    final class Cache {
        var key = ""
        var images: [Int: (NSImage, NSRect)] = [:]
    }

    static func draw(image: NSImage, side s: CGFloat, degrees: CGFloat, center c: NSPoint,
                     color: NSColor, scale: CGFloat, cache: Cache, alpha: CGFloat) {
        let deg = Int(degrees.rounded())
        let proj = project(side: s, degrees: CGFloat(deg))
        // Die Kachel steht mittig im Rahmen
        let shift = -(proj.minX + proj.maxX) / 2
        let center = NSPoint(x: c.x + shift, y: c.y)

        // Schatten auf dem „Boden“
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28 * alpha)
        shadow.shadowBlurRadius = s * 0.09
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.04)
        shadow.set()

        // Seitenfläche: Farbe der App, dunkler, mit leichtem Verlauf
        if let sidePts = proj.side {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: center.x + sidePts[0].x, y: center.y + sidePts[0].y))
            for pt in sidePts.dropFirst() { path.line(to: NSPoint(x: center.x + pt.x, y: center.y + pt.y)) }
            path.close()
            let base = color.usingColorSpace(.sRGB) ?? color
            let top = base.blended(withFraction: 0.15, of: .white) ?? base
            let bottom = base.blended(withFraction: 0.45, of: .black) ?? base
            (NSGradient(starting: top.withAlphaComponent(alpha), ending: bottom.withAlphaComponent(alpha)))?
                .draw(in: path, angle: -90)
            NSColor.black.withAlphaComponent(0.18 * alpha).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }

        // Vorderseite: perspektivisch verzerrtes Symbol
        let pixel = Int((s * scale).rounded())
        let key = "\(pixel)"
        if cache.key != key { cache.key = key; cache.images.removeAll() }
        if cache.images[deg] == nil, let warped = warp(image: image, pixel: pixel, proj: proj, scale: scale) {
            cache.images[deg] = warped
        }
        if let (img, rect) = cache.images[deg] {
            let r = rect.offsetBy(dx: center.x, dy: center.y)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Verzerrt das Symbol auf das projizierte Viereck. Rückgabe: Bild und Rechteck relativ zur Mitte (y nach unten).
    private static func warp(image: NSImage, pixel: Int, proj: Projection, scale: CGFloat) -> (NSImage, NSRect)? {
        var rect = NSRect(x: 0, y: 0, width: pixel, height: pixel)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: CGFloat(pixel) / CGFloat(cg.width),
                                                                           y: CGFloat(pixel) / CGFloat(cg.height)))
        // Core Image: y nach oben, Pixel
        func v(_ p: NSPoint) -> CIVector { CIVector(x: p.x * scale, y: -p.y * scale) }
        guard let filter = CIFilter(name: "CIPerspectiveTransform") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(v(proj.front[0]), forKey: "inputTopLeft")
        filter.setValue(v(proj.front[1]), forKey: "inputTopRight")
        filter.setValue(v(proj.front[2]), forKey: "inputBottomRight")
        filter.setValue(v(proj.front[3]), forKey: "inputBottomLeft")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0, extent.width < 4000, extent.height < 4000,
              let out = ciContext.createCGImage(output, from: extent) else { return nil }
        let size = NSSize(width: extent.width / scale, height: extent.height / scale)
        let r = NSRect(x: extent.minX / scale, y: -(extent.maxY / scale), width: size.width, height: size.height)
        return (NSImage(cgImage: out, size: size), r)
    }

    /// Mittlere Farbe eines Symbols (für die Seitenkante)
    static func averageColor(of image: NSImage) -> NSColor {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return .gray }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, n: CGFloat = 0
        for x in 0..<8 {
            for y in 0..<8 {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
                r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
            }
        }
        guard n > 0 else { return .gray }
        return NSColor(srgbRed: r / n, green: g / n, blue: b / n, alpha: 1)
    }
}
