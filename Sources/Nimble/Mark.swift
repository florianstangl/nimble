import AppKit

/// Das Nimble-Zeichen: drei Punkte, die in einem Bogen aufsteigen (wie im App-Symbol, `Icon/make_icon.swift`).
@MainActor
enum NimbleMark {
    /// Größe des Menüleisten-Bilds in pt
    static let size = NSSize(width: 20, height: 16)

    /// Punkte im 1024er-Raster des App-Symbols: Mittelpunkt, Radius, Deckkraft
    private static let dots: [(x: CGFloat, y: CGFloat, r: CGFloat, a: CGFloat)] = [
        (295, 360, 52, 0.45),
        (477, 440, 72, 0.75),
        (681, 616, 100, 1.0),
    ]
    private static let minX: CGFloat = 243, minY: CGFloat = 308, spanX: CGFloat = 538, spanY: CGFloat = 408
    private static var scale: CGFloat { min((size.width - 2) / spanX, (size.height - 2) / spanY) }
    private static var offset: CGPoint {
        CGPoint(x: (size.width - spanX * scale) / 2, y: (size.height - spanY * scale) / 2)
    }

    /// Großer Punkt im Bild (y nach oben): dort sitzt der orange Hinweis der Ablage
    static var bigDot: (center: CGPoint, radius: CGFloat) {
        let d = dots[2]
        return (CGPoint(x: offset.x + (d.x - minX) * scale, y: offset.y + (d.y - minY) * scale), d.r * scale)
    }

    /// Vorlagenbild für die Menüleiste (passt sich hell/dunkel an)
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            for d in dots {
                let c = CGPoint(x: offset.x + (d.x - minX) * scale, y: offset.y + (d.y - minY) * scale)
                let r = d.r * scale
                NSColor.black.withAlphaComponent(d.a).setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Nimble"
        return image
    }
}
