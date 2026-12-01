import AppKit

/// Ein Abschnitt der Menüleisten-Anzeige
private enum Segment {
    case meter(String, Double)
    case text(String, String)
    case battery(Double, Bool)

    var width: CGFloat {
        switch self {
        case .meter: return 34
        case .text: return 38
        case .battery: return 50
        }
    }
}


/// Systemwerte oben in der Menüleiste: CPU · GPU · RAM · freier Speicher · Akku · Lüfter
@MainActor
final class MenuBarStats: NSObject, NSMenuDelegate {
    private let store: DockStore
    private var item: NSStatusItem?
    private var subscription: UUID?

    init(store: DockStore) {
        self.store = store
        super.init()
    }

    /// Ein-/Ausblenden passend zu den Einstellungen
    func sync() {
        let cfg = store.config.stats
        let anything = cfg.showCPU || cfg.showGPU || cfg.showRAM || cfg.showDisk || cfg.showBattery || cfg.showFan
        if store.config.modules.system && cfg.menuBar && anything {
            if item == nil {
                let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let menu = NSMenu()
                menu.delegate = self
                it.menu = menu
                item = it
            }
            if subscription == nil {
                subscription = SystemStats.shared.subscribe { [weak self] snap in self?.render(snap) }
            } else {
                render(SystemStats.shared.current)
            }
        } else {
            if let subscription { SystemStats.shared.unsubscribe(subscription) }
            subscription = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
        }
    }

    // MARK: Zeichnen

    private func render(_ s: StatsSnapshot) {
        guard let button = item?.button else { return }
        let cfg = store.config.stats
        var segments: [Segment] = []
        if cfg.showCPU { segments.append(.meter("CPU", s.cpu)) }
        if cfg.showGPU, let gpu = s.gpu { segments.append(.meter("GPU", gpu)) }
        if cfg.showRAM { segments.append(.meter("RAM", s.ram)) }
        if cfg.showDisk { segments.append(.text("SSD", Self.shortBytes(s.diskFree))) }
        if cfg.showBattery, let level = s.battery { segments.append(.battery(level, s.charging)) }
        if cfg.showFan, let rpm = s.fans.map(\.rpm).max() { segments.append(.text("FAN", Self.shortRPM(rpm))) }
        button.image = Self.image(for: segments, colorful: cfg.colorful)
        button.imagePosition = .imageOnly
    }

    nonisolated private static func image(for segments: [Segment], colorful: Bool) -> NSImage {
        let spacing: CGFloat = 7
        let width = max(16, segments.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(segments.count - 1, 0)))
        let height: CGFloat = 22
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let small = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
            let value = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            // Einfarbig: Vorlage, die macOS selbst hell/dunkel färbt. Farbig: eigene Farben.
            let black: NSColor = colorful ? .labelColor : .black
            let cpuColor = NSColor(srgbRed: 0.20, green: 0.80, blue: 0.42, alpha: 1)
            let gpuColor = NSColor(srgbRed: 0.25, green: 0.60, blue: 1.0, alpha: 1)
            let ramColor = NSColor(srgbRed: 0.98, green: 0.70, blue: 0.10, alpha: 1)
            var x: CGFloat = 0
            for seg in segments {
                switch seg {
                case .meter(let label, let v):
                    // kleiner senkrechter Füllbalken
                    let bar = NSRect(x: x, y: 4, width: 4, height: 14)
                    black.withAlphaComponent(0.25).setFill()
                    NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
                    let barColor: NSColor
                    if !colorful { barColor = black }
                    else if label == "CPU" { barColor = cpuColor }
                    else if label == "GPU" { barColor = gpuColor }
                    else { barColor = ramColor }
                    barColor.setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: 4, width: 4, height: max(1.5, 14 * v)),
                                 xRadius: 1.5, yRadius: 1.5).fill()
                    draw(label, font: small, at: NSPoint(x: x + 7, y: 12), color: black.withAlphaComponent(0.7))
                    draw("\(Int((v * 100).rounded()))%", font: value, at: NSPoint(x: x + 7, y: 1), color: black)
                case .text(let label, let text):
                    draw(label, font: small, at: NSPoint(x: x, y: 12), color: black.withAlphaComponent(0.7))
                    draw(text, font: value, at: NSPoint(x: x, y: 1), color: black)
                case .battery(let level, let charging):
                    let body = NSRect(x: x, y: 6, width: 22, height: 11)
                    let outline = NSBezierPath(roundedRect: body, xRadius: 3, yRadius: 3)
                    outline.lineWidth = 1
                    black.withAlphaComponent(0.55).setStroke()
                    outline.stroke()
                    black.withAlphaComponent(0.55).setFill()
                    NSBezierPath(roundedRect: NSRect(x: body.maxX + 1, y: 9.5, width: 1.8, height: 4),
                                 xRadius: 0.9, yRadius: 0.9).fill()
                    let fillColor: NSColor = !colorful ? black : (level < 0.2 ? .systemRed : (charging ? ramColor : cpuColor))
                    fillColor.setFill()
                    let fill = NSRect(x: body.minX + 1.5, y: body.minY + 1.5,
                                      width: max(1.5, (body.width - 3) * level), height: body.height - 3)
                    NSBezierPath(roundedRect: fill, xRadius: 1.5, yRadius: 1.5).fill()
                    if charging, let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil) {
                        let cfg = NSImage.SymbolConfiguration(pointSize: 8, weight: .black)
                        let b = bolt.withSymbolConfiguration(cfg) ?? bolt
                        b.draw(in: NSRect(x: body.midX - 4, y: body.midY - 4.5, width: 8, height: 9),
                               from: .zero, operation: colorful ? .sourceOver : .destinationOut, fraction: 1)
                    }
                    draw("\(Int((level * 100).rounded()))%", font: value, at: NSPoint(x: x + 27, y: 5), color: black)
                }
                x += seg.width + spacing
            }
            return true
        }
        image.isTemplate = !colorful   // einfarbig passt sich automatisch an helle/dunkle Menüleiste an
        return image
    }

    nonisolated private static func draw(_ text: String, font: NSFont, at point: NSPoint, color: NSColor) {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]).draw(at: point)
    }

    /// Drehzahl für die Menüleiste: „2480“, ab 10 000 „10k“; ein stehender Lüfter zeigt „aus“
    nonisolated static func shortRPM(_ rpm: Double) -> String {
        if rpm < 1 { return "aus" }
        if rpm >= 10_000 { return "\(Int((rpm / 1000).rounded()))k" }
        return "\(Int((rpm / 10).rounded()) * 10)"
    }

    nonisolated private static func shortBytes(_ v: Double) -> String {
        let gb = v / 1_000_000_000
        if gb >= 1000 { return String(format: "%.1fT", gb / 1000) }
        return "\(Int(gb.rounded()))G"
    }

    nonisolated private static func rpmText(_ rpm: Double) -> String {
        Int((rpm / 10).rounded() * 10).formatted(.number.locale(Locale(identifier: "de_DE")))
    }

    // MARK: Menü beim Klick

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = SystemStats.shared.current
        func info(_ title: String) {
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            mi.isEnabled = false
            menu.addItem(mi)
        }
        info("CPU: \(SystemStats.percent(s.cpu))")
        if let gpu = s.gpu { info("GPU: \(SystemStats.percent(gpu))") }
        info("Arbeitsspeicher: \(SystemStats.bytes(s.ramUsed)) von \(SystemStats.bytes(s.ramTotal)) belegt")
        info("Festplatte: \(SystemStats.bytes(s.diskFree)) frei von \(SystemStats.bytes(s.diskTotal))")
        if let b = s.battery {
            info("Akku: \(SystemStats.percent(b))" + (s.charging ? " · lädt" : (s.onAC ? " · am Netzteil" : "")))
        }
        for (i, fan) in s.fans.enumerated() {
            let name = s.fans.count > 1 ? "Lüfter \(i + 1)" : "Lüfter"
            info("\(name): " + (fan.rpm < 1 ? "steht" : "\(Self.rpmText(fan.rpm)) U/min")
                 + " (\(Self.rpmText(fan.min))–\(Self.rpmText(fan.max)))")
        }
        menu.addItem(.separator())

        let cfg = store.config.stats
        // Häkchen als eigene Ansicht: Das Menü bleibt beim Anklicken offen
        func toggle(_ title: String, _ on: Bool, _ key: String) {
            let item = NSMenuItem()
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
            let box = NSButton(checkboxWithTitle: title, target: self, action: #selector(checkboxToggled(_:)))
            box.state = on ? .on : .off
            box.identifier = NSUserInterfaceItemIdentifier(key)
            box.font = NSFont.menuFont(ofSize: 0)
            box.frame = NSRect(x: 14, y: 2, width: 240, height: 18)
            container.addSubview(box)
            item.view = container
            menu.addItem(item)
        }
        toggle("CPU anzeigen", cfg.showCPU, "cpu")
        toggle("GPU anzeigen", cfg.showGPU, "gpu")
        toggle("RAM anzeigen", cfg.showRAM, "ram")
        toggle("Freien Speicher anzeigen", cfg.showDisk, "disk")
        toggle("Akku anzeigen", cfg.showBattery, "battery")
        if !s.fans.isEmpty { toggle("Lüfter anzeigen", cfg.showFan, "fan") }
        menu.addItem(.separator())
        toggle("Farbig", cfg.colorful, "colorful")
        menu.addItem(.separator())
        toggle("Systemwerte in der Menüleiste", true, "menubar")
    }

    @objc private func checkboxToggled(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        var cfg = store.config.stats
        switch key {
        case "cpu": cfg.showCPU.toggle()
        case "gpu": cfg.showGPU.toggle()
        case "ram": cfg.showRAM.toggle()
        case "disk": cfg.showDisk.toggle()
        case "battery": cfg.showBattery.toggle()
        case "fan": cfg.showFan.toggle()
        case "colorful": cfg.colorful.toggle()
        case "menubar":
            cfg.menuBar = false
            sender.enclosingMenuItem?.menu?.cancelTracking()
        default: break
        }
        store.config.stats = cfg
    }
}
