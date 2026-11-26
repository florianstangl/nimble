import AppKit

/// Baut den Hintergrund (Glas, Milchglas, einfarbig …) für Docks und die Systemkachel.
@MainActor
enum DockBackgroundFactory {
    static func make(style dock: DockStyle, size: NSSize) -> NSView {
        var dock = dock
        if dock.background != .solid { dock.tintStrength = 0 }   // Tönung gibt es nur bei „Einfarbig“
        let radius = CGFloat(dock.cornerRadius)
        let tint = NSColor(hex: dock.tintHex) ?? .white
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = radius

        func addFill(_ view: NSView) {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }

        func effectView(_ material: NSVisualEffectView.Material, dark: Bool) -> NSVisualEffectView {
            let v = NSVisualEffectView()
            v.material = material
            v.blendingMode = .behindWindow
            v.state = .active
            v.maskImage = DockBackgroundFactory.roundedMask(radius: radius)
            if dark { v.appearance = NSAppearance(named: .darkAqua) }
            return v
        }

        var tintHandled = false
        switch dock.background {
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = radius
                if dock.tintStrength > 0 {
                    glass.tintColor = tint.withAlphaComponent(CGFloat(dock.tintStrength))
                }
                addFill(glass)
                tintHandled = true
            } else {
                addFill(effectView(.hudWindow, dark: false))
            }
        case .frosted:
            addFill(effectView(.popover, dark: false))
        case .dark:
            addFill(effectView(.hudWindow, dark: true))
        case .solid:
            container.layer?.backgroundColor = tint.cgColor
            tintHandled = true
        case .none:
            // Für das Auge unsichtbar, aber das Dock nimmt Mausklicks an (sonst gehen sie durch)
            container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.012).cgColor
            tintHandled = true
        }

        if !tintHandled && dock.tintStrength > 0 {
            let overlay = NSView()
            overlay.wantsLayer = true
            overlay.layer?.cornerRadius = radius
            overlay.layer?.backgroundColor = tint.withAlphaComponent(CGFloat(dock.tintStrength)).cgColor
            addFill(overlay)
        }

        if dock.border && dock.background != .none {
            container.layer?.borderWidth = 1
            container.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.15).cgColor
        }
        container.alphaValue = CGFloat(dock.backgroundOpacity)
        return container
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let r = max(radius, 0)
        let d = r * 2 + 1
        let image = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }

}

/// Leicht abdunkelnde bzw. aufhellende Fläche hinter Text in Kacheln.
/// Sorgt dafür, dass Schrift im hellen wie im dunklen Modus und auf jedem Hintergrundbild lesbar bleibt.
/// Passt sich beim Umschalten zwischen Hell und Dunkel automatisch an.
final class ScrimView: NSView {
    var cornerRadius: CGFloat = 18

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = dark ? NSColor.black.withAlphaComponent(0.30) : NSColor.white.withAlphaComponent(0.55)
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
}
