import AppKit

extension NSScreen {
    /// Ersatz, falls macOS (kurzzeitig) keinen Bildschirm meldet
    static let fallbackFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// Bildschirm unter dem Mauszeiger – dort arbeitet man gerade (bei mehreren Monitoren
    /// nicht unbedingt `NSScreen.main`, der dem Tastaturfokus folgt)
    static var underMouse: NSScreen? {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main ?? screens.first
    }

    /// Sichtbarer Bereich (ohne Menüleiste und macOS-Dock) des Hauptbildschirms
    static var mainVisibleFrame: NSRect {
        (main ?? screens.first)?.visibleFrame ?? fallbackFrame
    }

    /// Sichtbarer Bereich des Bildschirms unter dem Mauszeiger
    static var visibleFrameUnderMouse: NSRect {
        underMouse?.visibleFrame ?? fallbackFrame
    }
}

// MARK: - Bildschirm-Aufbau (für die Anordnung der Docks je Aufbau)

/// Welche Bildschirme angeschlossen sind – „Nur Laptop“, „Laptop + LG UltraWide“ … Erkannt an Hersteller, Modell und
/// Seriennummer, nicht an Auflösung oder Reihenfolge. Der eingebaute Bildschirm heißt immer „builtin“.
@MainActor
enum ScreenSetup {
    static func isBuiltin(_ screen: NSScreen) -> Bool {
        screen.displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false
    }

    static func key(_ screen: NSScreen) -> String {
        guard let id = screen.displayID else { return screen.localizedName }
        if CGDisplayIsBuiltin(id) != 0 { return "builtin" }
        return "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static var currentKey: String { NSScreen.screens.map(key).sorted().joined(separator: "+") }

    static var currentName: String {
        let screens = NSScreen.screens
        let others = screens.filter { !isBuiltin($0) }.map(\.localizedName)
        if others.isEmpty { return screens.contains(where: isBuiltin) ? "Nur Laptop" : "Bildschirm" }
        return ((screens.contains(where: isBuiltin) ? ["Laptop"] : []) + others).joined(separator: " + ")
    }

    /// Sichtbare Bereiche, Hauptbildschirm (mit Menüleiste) zuerst
    static var areas: [ScreenArea] {
        NSScreen.screens.map {
            let f = $0.visibleFrame
            return ScreenArea(key: key($0), x: f.minX, y: f.minY, width: f.width, height: f.height)
        }
    }

    /// Anordnung der festen Docks für den aktuellen Aufbau
    static func layout(for docks: [DockConfig]) -> ScreenLayout {
        var placements: [String: DockPlacement] = [:]
        for d in docks where d.mode == .pinned {
            placements[d.id.uuidString] = DockPlacement(originX: d.originX, originY: d.originY, visible: d.visible, level: d.level)
        }
        return ScreenLayout(name: currentName, screens: areas, docks: placements)
    }

    /// Neuer Aufbau: gespeicherte Anordnung laden. Docks ohne gespeicherte Lage (oder ein ganz neuer Aufbau)
    /// werden aus dem vorigen Aufbau übertragen.
    static func apply(saved: ScreenLayout?, previous: ScreenLayout?, to docks: inout [DockConfig], screens: [ScreenArea]) {
        for i in docks.indices where docks[i].mode == .pinned {
            if let p = saved?.docks[docks[i].id.uuidString] {
                docks[i].originX = p.originX
                docks[i].originY = p.originY
                docks[i].visible = p.visible
                docks[i].level = p.level
            } else if let previous, let p = previous.docks[docks[i].id.uuidString] {
                place(&docks[i], p, from: previous.screens, to: screens, keepLevel: false)
            }
        }
    }

    /// Anordnung eines anderen Aufbaus auf die aktuellen Bildschirme übertragen
    static func adopt(_ source: ScreenLayout, to docks: inout [DockConfig], screens: [ScreenArea], keepLevel: Bool) {
        for i in docks.indices where docks[i].mode == .pinned {
            guard let p = source.docks[docks[i].id.uuidString] else { continue }
            place(&docks[i], p, from: source.screens, to: screens, keepLevel: keepLevel)
        }
    }

    private static func place(_ dock: inout DockConfig, _ p: DockPlacement, from: [ScreenArea], to: [ScreenArea], keepLevel: Bool) {
        dock.visible = p.visible
        dock.level = p.level
        guard let x = p.originX, let y = p.originY else { return }
        let t = transfer(CGPoint(x: x, y: y), from: from, to: to)
        dock.originX = Double(t.point.x)
        dock.originY = Double(t.point.y)
        // Vom verschwundenen Bildschirm geholt: auf dem (meist kleineren) Bildschirm nicht über die Fenster legen
        if t.moved && !keepLevel { dock.level = .desktop }
    }

    /// Ecke eines Docks in einen anderen Aufbau übertragen: gleicher Bildschirm → gleiche Stelle (bei anderer
    /// Auflösung anteilig); Bildschirm fehlt → an dieselbe anteilige Stelle des Hauptbildschirms (`moved`).
    static func transfer(_ p: CGPoint, from: [ScreenArea], to: [ScreenArea]) -> (point: CGPoint, moved: Bool) {
        func distance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
        }
        guard let src = from.min(by: { distance($0.rect) < distance($1.rect) }) else { return (p, false) }
        func map(_ a: CGRect, _ b: CGRect) -> CGPoint {
            let fx = min(max((p.x - a.minX) / max(a.width, 1), 0), 1)
            let fy = min(max((p.y - a.minY) / max(a.height, 1), 0), 1)
            return CGPoint(x: (b.minX + fx * b.width).rounded(), y: (b.minY + fy * b.height).rounded())
        }
        if let same = to.first(where: { $0.key == src.key }) {
            return (same.rect == src.rect ? p : map(src.rect, same.rect), false)
        }
        guard let target = to.first else { return (p, false) }
        return (map(src.rect, target.rect), true)
    }
}
