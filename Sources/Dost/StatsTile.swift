import AppKit

/// Ein Eintrag in den Top-Listen (CPU, GPU, RAM)
struct TopEntry: Sendable {
    let name: String
    let fraction: Double     // für den Balken, 0…1
    let text: String         // z. B. "23 %" oder "1,2 GB"
}

/// Schwebende Kachel mit animierten Systemwerten – sieht aus wie ein Dock, nur mit Anzeigen.
@MainActor
final class StatsTileController {
    private let store: DockStore
    private var panel: DockPanel?
    private var tileView: StatsTileView?
    private var subscription: UUID?
    private var fastTimer: Timer?
    private var slowTimer: Timer?
    private var lastGPU: [String: Double] = [:]
    private var lastGPUTime = Date()

    init(store: DockStore) {
        self.store = store
    }

    func sync() {
        let cfg = store.config.stats
        guard cfg.tileVisible && store.config.modules.system else {
            panel?.orderOut(nil)
            tileView?.stopAnimating()
            fastTimer?.invalidate(); fastTimer = nil
            slowTimer?.invalidate(); slowTimer = nil
            if let subscription { SystemStats.shared.unsubscribe(subscription) }
            subscription = nil
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.level = cfg.tileLevel == .front ? .floating : DockPanel.desktopLevel

        // Hintergrund im globalen Dock-Design
        if let root = panel.contentView, let tileView {
            root.subviews.filter { $0 !== tileView }.forEach { $0.removeFromSuperview() }
            let bg = DockBackgroundFactory.make(style: store.config.globalStyle, size: root.bounds.size)
            bg.frame = root.bounds
            bg.autoresizingMask = [.width, .height]
            root.addSubview(bg, positioned: .below, relativeTo: tileView)
            let scrim = ScrimView(frame: root.bounds)
            scrim.autoresizingMask = [.width, .height]
            scrim.cornerRadius = CGFloat(store.config.globalStyle.cornerRadius)
            root.addSubview(scrim, positioned: .below, relativeTo: tileView)
        }

        if let x = cfg.tileX, let y = cfg.tileY,
           NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: x + 20, y: y - 20)) }) {
            if abs(panel.topLeft.x - x) > 0.5 || abs(panel.topLeft.y - y) > 0.5 {
                panel.setTopLeft(NSPoint(x: x, y: y))
            }
        } else if !panel.isVisible, let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setTopLeft(NSPoint(x: vf.maxX - panel.frame.width - 24, y: vf.maxY - 24))
        }
        panel.orderFrontRegardless()
        tileView?.startAnimating()
        if subscription == nil {
            subscription = SystemStats.shared.subscribe { [weak self] snap in self?.tileView?.update(snap) }
        }
        if fastTimer == nil {
            refreshCPUandGPU()
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshCPUandGPU() }
            }
            RunLoop.main.add(t, forMode: .common)
            fastTimer = t
        }
        if slowTimer == nil {
            refreshRAM()
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRAM() }
            }
            RunLoop.main.add(t, forMode: .common)
            slowTimer = t
        }
    }

    // MARK: Wer belastet was?

    /// Hilfsprozesse ihrer App zuordnen ("Google Chrome Helper (Renderer)" → "Google Chrome")
    nonisolated private static func appName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if let r = name.range(of: " Helper") { name = String(name[..<r.lowerBound]) }
        return name
    }

    private func refreshCPUandGPU() {
        let cores = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let raw = ConsoleWindowController.run("/bin/ps", ["-Aceo", "pcpu=,comm="])
            var totals: [String: Double] = [:]
            for line in raw.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2, let pcpu = Double(parts[0].replacingOccurrences(of: ",", with: ".")) else { continue }
                totals[StatsTileController.appName(String(parts[1])), default: 0] += pcpu
            }
            let cpuTop = totals.sorted { $0.value > $1.value }.prefix(5).map { entry -> TopEntry in
                let share = entry.value / 100 / cores
                return TopEntry(name: entry.key, fraction: min(share, 1), text: "\(Int((share * 100).rounded())) %")
            }
            let gpuNow = SystemStats.gpuClientTimes()
            Task { @MainActor in
                guard let self else { return }
                self.tileView?.cpuTop = Array(cpuTop)
                self.updateGPU(gpuNow)
            }
        }
    }

    private func updateGPU(_ now: [String: Double]) {
        let elapsed = Date().timeIntervalSince(lastGPUTime) * 1_000_000_000   // Nanosekunden
        lastGPUTime = Date()
        var shares: [String: Double] = [:]
        if !lastGPU.isEmpty && elapsed > 0 {
            for (raw, time) in now {
                let delta = time - (lastGPU[raw] ?? time)
                guard delta > 0 else { continue }
                shares[Self.appName(raw), default: 0] += delta / elapsed
            }
        }
        lastGPU = now
        tileView?.gpuTop = shares.sorted { $0.value > $1.value }.prefix(5).map {
            TopEntry(name: $0.key, fraction: min($0.value, 1), text: "\(Int((min($0.value, 1) * 100).rounded())) %")
        }
        tileView?.gpuAvailable = !now.isEmpty
    }

    private func refreshRAM() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let raw = ConsoleWindowController.run("/bin/ps", ["-Aceo", "rss=,comm="])
            var totals: [String: Double] = [:]
            for line in raw.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2, let kb = Double(parts[0]) else { continue }
                totals[StatsTileController.appName(String(parts[1])), default: 0] += kb * 1024
            }
            let total = Double(ProcessInfo.processInfo.physicalMemory)
            let top = totals.sorted { $0.value > $1.value }.prefix(5).map {
                TopEntry(name: $0.key, fraction: min($0.value / total, 1), text: SystemStats.bytes($0.value))
            }
            Task { @MainActor in self?.tileView?.ramTop = Array(top) }
        }
    }

    // MARK: Fenster

    private func makePanel() -> DockPanel {
        let size = NSSize(width: 340, height: StatsTileView.compactHeight)
        let panel = DockPanel(dockID: UUID())
        panel.setContentSize(size)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        let view = StatsTileView(frame: root.bounds)
        view.autoresizingMask = [.width, .height]
        root.addSubview(view)
        panel.contentView = root
        tileView = view

        let menu = NSMenu()
        let hide = NSMenuItem(title: "Systemkachel ausblenden", action: #selector(StatsTileView.hideTile(_:)), keyEquivalent: "")
        hide.target = view
        menu.addItem(hide)
        view.menu = menu
        view.onHide = { [weak self] in self?.store.config.stats.tileVisible = false }
        view.onHeightChange = { [weak panel] height in
            guard let panel else { return }
            let top = panel.frame.maxY
            var f = panel.frame
            f.size.height = height
            f.origin.y = top - height
            panel.suppressMoveCallback = true
            panel.setFrame(f, display: true, animate: false)
            panel.suppressMoveCallback = false
            panel.invalidateShadow()
        }

        panel.onMoved = { [weak self] point in
            guard let self else { return }
            if self.store.config.stats.tileX != Double(point.x) || self.store.config.stats.tileY != Double(point.y) {
                self.store.config.stats.tileX = Double(point.x)
                self.store.config.stats.tileY = Double(point.y)
            }
        }
        return panel
    }
}

// MARK: - Die animierte Anzeige

final class StatsTileView: NSView {
    static let compactHeight: CGFloat = 206
    static let detailHeight: CGFloat = 312

    var onHide: (@MainActor () -> Void)?
    var onHeightChange: (@MainActor (CGFloat) -> Void)?
    var cpuTop: [TopEntry] = [] { didSet { needsDisplay = true } }
    var gpuTop: [TopEntry] = [] { didSet { needsDisplay = true } }
    var ramTop: [TopEntry] = [] { didSet { needsDisplay = true } }
    var gpuAvailable = true

    private var target = StatsSnapshot()
    private var shown = StatsSnapshot()          // weich hinterherlaufende Werte
    private var phase: CGFloat = 0               // für kreisende Punkte und Lauflicht
    private var animationTimer: Timer?
    private var hoveredRing: Int? { didSet { if oldValue != hoveredRing { layoutChanged() } } }
    private var hoveringDisk = false { didSet { if oldValue != hoveringDisk { needsDisplay = true } } }
    private var pinned = false { didSet { layoutChanged() } }
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    private let green = NSColor(srgbRed: 0.22, green: 0.88, blue: 0.48, alpha: 1)
    private let blue = NSColor(srgbRed: 0.23, green: 0.64, blue: 1.0, alpha: 1)
    private let yellow = NSColor(srgbRed: 1.0, green: 0.83, blue: 0.23, alpha: 1)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }   // Ziehen selbst steuern, damit Klicks ankommen

    @objc func hideTile(_ sender: Any?) { onHide?() }

    private var showsDetails: Bool { hoveredRing != nil || pinned }

    private func layoutChanged() {
        onHeightChange?(showsDetails ? Self.detailHeight : Self.compactHeight)
        needsDisplay = true
    }

    func update(_ snapshot: StatsSnapshot) {
        target = snapshot
        shown.diskFree = snapshot.diskFree
        shown.diskTotal = snapshot.diskTotal
        shown.battery = snapshot.battery
        shown.charging = snapshot.charging
        shown.ramTotal = snapshot.ramTotal
    }

    func startAnimating() {
        guard animationTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        animationTimer = t
    }

    func stopAnimating() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func step() {
        // Nicht sichtbar (verdeckt, anderer Schreibtisch) → nichts zeichnen
        guard let window, window.occlusionState.contains(.visible) else { return }
        func ease(_ a: Double, _ b: Double) -> Double { a + (b - a) * 0.22 }
        shown.cpu = ease(shown.cpu, target.cpu)
        shown.gpu = ease(shown.gpu ?? 0, target.gpu ?? 0)
        shown.ramUsed = ease(shown.ramUsed, target.ramUsed)
        phase += 0.07
        if phase > .pi * 2 { phase -= .pi * 2 }
        needsDisplay = true
    }

    // MARK: Maus: Ringe erkennen, Pfeil klicken, Kachel ziehen

    private func ringCenter(_ i: Int) -> NSPoint { NSPoint(x: 56 + CGFloat(i) * 104, y: 70) }
    private var chevronRect: NSRect { NSRect(x: bounds.width - 30, y: 6, width: 22, height: 20) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        var ring: Int?
        for i in 0..<3 where hypot(p.x - ringCenter(i).x, p.y - ringCenter(i).y) < 40 { ring = i }
        // Im aufgeklappten Bereich bleibt die Auswahl stehen, damit man in Ruhe lesen kann
        let footTop = showsDetails ? 280.0 : 174.0
        hoveringDisk = p.y > footTop && p.x < 250
        if ring == nil && hoveredRing != nil && p.y > 112 { return }
        hoveredRing = ring
    }

    override func mouseExited(with event: NSEvent) {
        hoveredRing = nil
        hoveringDisk = false
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if chevronRect.insetBy(dx: -4, dy: -4).contains(p) {
            pinned.toggle()
            return
        }
        window?.performDrag(with: event)
    }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let label = NSColor.labelColor
        let secondary = NSColor.secondaryLabelColor

        // Kopfzeile
        text("SYSTEM", at: NSPoint(x: 16, y: 10), size: 10, weight: .bold, color: secondary, kern: 2)
        let dotAlpha = 0.4 + 0.6 * abs(sin(phase * 2))
        green.withAlphaComponent(dotAlpha).setFill()
        NSBezierPath(ovalIn: NSRect(x: w - 50, y: 13, width: 7, height: 7)).fill()
        text("LIVE", at: NSPoint(x: w - 78, y: 10), size: 9, weight: .bold, color: secondary, kern: 1)
        // Ausklapp-Pfeil
        if let chevron = NSImage(systemSymbolName: pinned ? "chevron.up.circle.fill" : "chevron.down.circle",
                                 accessibilityDescription: "Details") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [secondary]))
            let img = chevron.withSymbolConfiguration(cfg) ?? chevron
            let s = img.size
            img.draw(in: NSRect(x: chevronRect.midX - s.width / 2, y: chevronRect.midY - s.height / 2, width: s.width, height: s.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        // Drei Ringe
        let ramFraction = target.ramTotal > 0 ? shown.ramUsed / target.ramTotal : 0
        let rings: [(String, Double, NSColor, Bool)] = [
            ("CPU", shown.cpu, green, true),
            ("GPU", shown.gpu ?? 0, blue, target.gpu != nil),
            ("RAM", ramFraction, yellow, true)
        ]
        for (i, ring) in rings.enumerated() {
            drawRing(center: ringCenter(i), radius: 30, value: ring.1, color: ring.2,
                     title: ring.0, available: ring.3, offset: CGFloat(i), highlighted: hoveredRing == i)
        }

        // Verlaufsgraph der letzten 90 Sekunden
        let graph = NSRect(x: 16, y: 118, width: w - 32, height: 46)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: graph, xRadius: 8, yRadius: 8).fill()
        let stats = SystemStats.shared
        drawSparkline(stats.ramHistory, in: graph, color: yellow, strong: hoveredRing == nil || hoveredRing == 2)
        drawSparkline(stats.gpuHistory, in: graph, color: blue, strong: hoveredRing == nil || hoveredRing == 1)
        drawSparkline(stats.cpuHistory, in: graph, color: green, strong: hoveredRing == nil || hoveredRing == 0)
        let scanX = graph.minX + (graph.width * (phase / (.pi * 2)))
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(rect: NSRect(x: scanX, y: graph.minY + 4, width: 1, height: graph.height - 8)).fill()

        // Details: Top 5 des berührten Rings – oder Übersicht mit Top 3 je Ring
        var footY: CGFloat = 178
        if let ring = hoveredRing {
            let titles = ["CPU – WER RECHNET GERADE?", "GPU – WER ZEICHNET GERADE?", "RAM – WER BELEGT SPEICHER?"]
            let lists = [cpuTop, gpuTop, ramTop]
            text(titles[ring], at: NSPoint(x: 16, y: 176), size: 9, weight: .bold, color: rings[ring].2, kern: 1)
            let list = lists[ring]
            if list.isEmpty {
                text(ring == 1 && !gpuAvailable ? "Keine Daten zur GPU verfügbar" : "Gerade nichts Nennenswertes",
                     at: NSPoint(x: 16, y: 194), size: 10, weight: .regular, color: secondary)
            }
            for (i, entry) in list.prefix(5).enumerated() {
                drawRow(entry, y: 192 + CGFloat(i) * 16, x: 16, width: w - 32, color: rings[ring].2, rank: i)
            }
            footY = 284
        } else if pinned {
            let lists = [cpuTop, gpuTop, ramTop]
            for i in 0..<3 {
                let colX = 16 + CGFloat(i) * 104
                for (r, entry) in lists[i].prefix(3).enumerated() {
                    let y = 176 + CGFloat(r) * 34
                    let name = entry.name.count > 13 ? String(entry.name.prefix(12)) + "…" : entry.name
                    text(name, at: NSPoint(x: colX, y: y), size: 9.5, weight: .medium, color: label)
                    let bar = NSRect(x: colX, y: y + 15, width: 60, height: 5)
                    label.withAlphaComponent(0.08).setFill()
                    NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
                    rings[i].2.withAlphaComponent(0.9 - CGFloat(r) * 0.2).setFill()
                    NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(2, bar.width * CGFloat(entry.fraction)), height: bar.height),
                                 xRadius: 2.5, yRadius: 2.5).fill()
                    text(entry.text, at: NSPoint(x: colX + 64, y: y + 11), size: 9, weight: .regular, color: secondary)
                }
                if lists[i].isEmpty {
                    text("–", at: NSPoint(x: colX, y: 176), size: 10, weight: .regular, color: secondary)
                }
            }
            footY = 284
        }

        // Fußzeile: Speicher und Akku
        // Balken = wie voll die Festplatte ist; Text = Gesamtgröße (beim Drüberfahren: belegt / frei)
        let diskUsedBytes = max(target.diskTotal - target.diskFree, 0)
        let diskUsed = diskUsedBytes / max(target.diskTotal, 1)
        text("SSD", at: NSPoint(x: 16, y: footY), size: 9, weight: .bold, color: secondary, kern: 1)
        let bar = NSRect(x: 44, y: footY + 3, width: 90, height: 7)
        label.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3.5, yRadius: 3.5).fill()
        (diskUsed > 0.9 ? NSColor.systemRed : blue).setFill()
        NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(max(diskUsed, 0), 1)), height: bar.height),
                     xRadius: 3.5, yRadius: 3.5).fill()
        let diskText = hoveringDisk
            ? "\(SystemStats.bytes(diskUsedBytes)) belegt · \(SystemStats.bytes(target.diskFree)) frei"
            : "\(SystemStats.bytes(target.diskTotal)) · \(Int((diskUsed * 100).rounded()))% voll"
        text(diskText, at: NSPoint(x: 140, y: footY), size: 9, weight: .medium, color: secondary)

        if let level = target.battery {
            let body = NSRect(x: w - 84, y: footY, width: 26, height: 13)
            let outline = NSBezierPath(roundedRect: body, xRadius: 4, yRadius: 4)
            outline.lineWidth = 1.2
            label.withAlphaComponent(0.5).setStroke()
            outline.stroke()
            label.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: NSRect(x: body.maxX + 1.5, y: body.midY - 3, width: 2.5, height: 6), xRadius: 1, yRadius: 1).fill()
            let color: NSColor = level < 0.2 ? .systemRed : (target.charging ? yellow : green)
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: body.minX + 2, y: body.minY + 2, width: (body.width - 4) * CGFloat(level), height: body.height - 4),
                         xRadius: 2.5, yRadius: 2.5).fill()
            if target.charging {
                text("⚡︎", at: NSPoint(x: body.midX - 5, y: body.minY - 1), size: 10, weight: .bold, color: label)
            }
            text("\(Int((level * 100).rounded()))%", at: NSPoint(x: body.maxX + 7, y: footY - 1), size: 11, weight: .semibold, color: label)
        }
    }

    private func drawRow(_ entry: TopEntry, y: CGFloat, x: CGFloat, width: CGFloat, color: NSColor, rank: Int) {
        let name = entry.name.count > 24 ? String(entry.name.prefix(23)) + "…" : entry.name
        text(name, at: NSPoint(x: x, y: y), size: 10, weight: .regular, color: .labelColor)
        let barRect = NSRect(x: x + 150, y: y + 4, width: width - 150 - 56, height: 6)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 3, yRadius: 3).fill()
        color.withAlphaComponent(0.9 - CGFloat(rank) * 0.13).setFill()
        NSBezierPath(roundedRect: NSRect(x: barRect.minX, y: barRect.minY,
                                         width: max(2, barRect.width * CGFloat(entry.fraction)), height: barRect.height),
                     xRadius: 3, yRadius: 3).fill()
        text(entry.text, at: NSPoint(x: x + width - 50, y: y), size: 10, weight: .medium, color: .secondaryLabelColor)
    }

    private func drawRing(center: NSPoint, radius: CGFloat, value: Double, color: NSColor,
                          title: String, available: Bool, offset: CGFloat, highlighted: Bool) {
        if highlighted {
            color.withAlphaComponent(0.12).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - radius - 10, y: center.y - radius - 10,
                                        width: (radius + 10) * 2, height: (radius + 10) * 2)).fill()
        }
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = 6
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        track.stroke()

        if available {
            let v = CGFloat(min(max(value, 0), 1))
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + 360 * v, clockwise: false)
            arc.lineWidth = 6
            arc.lineCapStyle = .round
            color.setStroke()
            arc.stroke()

            let a = phase * (1 + offset * 0.3) + offset
            let p = NSPoint(x: center.x + cos(a) * (radius + 7), y: center.y + sin(a) * (radius + 7))
            color.withAlphaComponent(0.8).setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)).fill()
        }

        let valueText = available ? "\(Int((value * 100).rounded()))%" : "–"
        let str = NSAttributedString(string: valueText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ])
        let size = str.size()
        str.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2 - 2))
        let t = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 8, weight: .bold),
            .foregroundColor: highlighted ? color : NSColor.secondaryLabelColor,
            .kern: 1
        ])
        let ts = t.size()
        t.draw(at: NSPoint(x: center.x - ts.width / 2, y: center.y + 8))
    }

    private func drawSparkline(_ values: [Double], in rect: NSRect, color: NSColor, strong: Bool) {
        guard values.count > 1 else { return }
        let n = SystemStats.shared.historyLength
        let stepX = rect.width / CGFloat(max(n - 1, 1))
        let startX = rect.maxX - stepX * CGFloat(values.count - 1)
        let inner = rect.insetBy(dx: 0, dy: 5)
        let line = NSBezierPath()
        for (i, v) in values.enumerated() {
            let p = NSPoint(x: startX + CGFloat(i) * stepX, y: inner.maxY - inner.height * CGFloat(min(max(v, 0), 1)))
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: rect.maxX, y: inner.maxY))
        fill.line(to: NSPoint(x: startX, y: inner.maxY))
        fill.close()
        color.withAlphaComponent(strong ? 0.12 : 0.03).setFill()
        fill.fill()
        line.lineWidth = strong ? 1.6 : 1
        color.withAlphaComponent(strong ? 1 : 0.3).setStroke()
        line.stroke()
    }

    private func text(_ string: String, at point: NSPoint, size: CGFloat, weight: NSFont.Weight,
                      color: NSColor, kern: CGFloat = 0) {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .kern: kern
        ]).draw(at: point)
    }
}
