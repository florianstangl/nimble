import AppKit
import SwiftUI

// MARK: - Zeitleiste des Editors

/// Maße der Zeitleiste – die Spurnamen links (SwiftUI) nutzen dieselben
enum TimelineMetrics {
    static let ruler: CGFloat = 24
    static let video: CGFloat = 58
    static let audio: CGFloat = 46
    static let gap: CGFloat = 6
    /// Rand links und rechts in der Zeitleiste
    static let pad: CGFloat = 12

    static func height(audioLanes n: Int) -> CGFloat { ruler + gap + video + CGFloat(n) * (gap + audio) + gap }

    /// Farbe einer Tonspur: Mikrofon orange, Systemton türkis, sonst grün
    static func color(for s: VideoEditModel.Source) -> NSColor {
        s.isMic ? .systemOrange : (s.name == "Systemton" ? .systemTeal : .systemGreen)
    }
    static func swiftUIColor(for s: VideoEditModel.Source) -> Color { Color(nsColor: color(for: s)) }
}

struct TimelineRepresentable: NSViewRepresentable {
    @ObservedObject var model: VideoEditModel
    func makeNSView(context: Context) -> TimelineView { TimelineView(model: model) }
    func updateNSView(_ nsView: TimelineView, context: Context) { nsView.refresh() }
}

/// Zeigt das Ergebnis: Zeitlineal, Bildspur mit Vorschaubildern, je Tonquelle eine Spur mit Wellenform.
/// Schnitte sind Lücken zwischen Teilen, stille Ton-Stellen grau. Klick setzt die rote Linie und wählt den Teil,
/// Ziehen spult, Rechtsklick bietet Schneiden/Löschen an. Zwei Finger verschieben, auseinander vergrößert.
final class TimelineView: NSView {
    private let model: VideoEditModel
    /// Verschiebung in Punkten (bei Vergrößerung)
    private var offset: CGFloat = 0
    private var lastZoom: Double = 1
    private var hoverX: CGFloat?
    private var scrubbing = false

    init(model: VideoEditModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    // MARK: Umrechnung

    private var visibleWidth: CGFloat { max(bounds.width - 2 * TimelineMetrics.pad, 10) }

    /// Punkte je Sekunde
    @MainActor private var pps: CGFloat {
        visibleWidth / CGFloat(max(model.timeline.length, 0.1)) * CGFloat(model.zoom)
    }

    @MainActor private var maxOffset: CGFloat { max(0, CGFloat(model.timeline.length) * pps - visibleWidth) }

    @MainActor private func x(_ t: Double) -> CGFloat { TimelineMetrics.pad + CGFloat(t) * pps - offset }

    @MainActor private func time(_ x: CGFloat) -> Double {
        min(max(Double((x - TimelineMetrics.pad + offset) / pps), 0), model.timeline.length)
    }

    /// Rechteck der Spur Nummer `index` (0 = Bild)
    private func laneRect(_ index: Int) -> NSRect {
        let m = TimelineMetrics.self
        let y = index == 0 ? m.ruler + m.gap : m.ruler + m.gap + m.video + m.gap + CGFloat(index - 1) * (m.audio + m.gap)
        return NSRect(x: 0, y: y, width: bounds.width, height: index == 0 ? m.video : m.audio)
    }

    @MainActor private func lane(at y: CGFloat) -> Int? {
        for (i, id) in model.lanes.enumerated() where laneRect(i).insetBy(dx: 0, dy: -TimelineMetrics.gap / 2).contains(NSPoint(x: 1, y: y)) {
            return id
        }
        return nil
    }

    @MainActor private func clampOffset() { offset = min(max(offset, 0), maxOffset) }

    /// Vergrößern, ohne dass sich die Stelle unter `anchorX` bewegt
    @MainActor private func setZoom(_ z: Double, anchorX: CGFloat) {
        let t = time(anchorX)
        model.zoom = min(max(z, 1), model.maxZoom)
        lastZoom = model.zoom
        offset = TimelineMetrics.pad + CGFloat(t) * pps - anchorX
        clampOffset()
        needsDisplay = true
    }

    /// Nach jeder Modelländerung: Zoom vom Regler übernehmen, beim Abspielen mitlaufen, neu zeichnen
    func refresh() {
        MainActor.assumeIsolated {
            if model.zoom != lastZoom {
                let px = x(model.current)
                let anchor = px >= 0 && px <= bounds.width ? px : bounds.midX
                let t = time(anchor)
                lastZoom = model.zoom
                offset = TimelineMetrics.pad + CGFloat(t) * pps - anchor
            }
            if model.playing || scrubbing {
                let px = x(model.current)
                if px > bounds.width - TimelineMetrics.pad - 30 || px < TimelineMetrics.pad {
                    offset = CGFloat(model.current) * pps - visibleWidth * (model.playing ? 0.15 : 0.5)
                }
            }
            clampOffset()
            needsDisplay = true
        }
    }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            let tl = model.timeline
            NSColor(white: 0.1, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
            drawRuler()
            guard model.loaded else { return }

            // Bildspur
            let videoLane = laneRect(0)
            for seg in tl.segments(lane: EditState.video) { drawVideo(seg, in: videoLane) }
            // Tonspuren
            for (i, s) in model.sources.enumerated() {
                let r = laneRect(i + 1)
                for seg in tl.segments(lane: s.id) { drawAudio(seg, source: s, in: r) }
            }
            drawSelection()
            // Maus-Linie (wo ein Klick hinspringt)
            if let hx = hoverX, !scrubbing {
                NSColor.white.withAlphaComponent(0.35).setFill()
                NSRect(x: hx - 0.5, y: TimelineMetrics.ruler, width: 1, height: bounds.height - TimelineMetrics.ruler).fill()
            }
            drawPlayhead()
        }
    }

    @MainActor private func segmentRect(_ seg: ClosedRange<Double>, in lane: NSRect) -> NSRect {
        let x0 = x(model.timeline.output(seg.lowerBound)), x1 = x(model.timeline.output(seg.upperBound))
        return NSRect(x: x0 + 1, y: lane.minY, width: max(1, x1 - x0 - 2), height: lane.height)
    }

    @MainActor private func drawRuler() {
        let m = TimelineMetrics.self
        let pps = self.pps
        let candidates: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1200, 1800, 3600]
        let major = candidates.first { $0 * Double(pps) >= 64 } ?? 3600
        let minor = major / 5 * Double(pps) >= 7 ? major / 5 : major
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                                                    .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
        let from = time(0), to = time(bounds.width)
        // Striche als ganze Vielfache zählen – aufaddierte Zehntel würden zu „0:00,9“ statt „0:01,0“
        let perMajor = max(1, Int((major / minor).rounded()))
        var k = Int((from / minor).rounded(.down))
        while Double(k) * minor <= to + minor {
            let t = Double(k) * minor
            k += 1
            let px = x(t)
            let isMajor = (k - 1) % perMajor == 0
            NSColor.white.withAlphaComponent(isMajor ? 0.35 : 0.15).setFill()
            let h: CGFloat = isMajor ? 8 : 4
            NSRect(x: px - 0.5, y: m.ruler - h, width: 1, height: h).fill()
            if isMajor && px >= 0 && px <= bounds.width && t <= model.timeline.length + 0.001 {
                var label = VideoEditModel.clock(t)
                if major >= 1, label.hasSuffix(",0") { label.removeLast(2) }
                (label as NSString).draw(at: NSPoint(x: px + 3, y: 3), withAttributes: attrs)
            }
        }
    }

    @MainActor private func drawVideo(_ seg: ClosedRange<Double>, in lane: NSRect) {
        let r = segmentRect(seg, in: lane)
        guard r.maxX >= 0, r.minX <= bounds.width else { return }
        // Standbild: überall das erste Bild der Stelle, dazu ein Hinweis
        let still = model.state.frozen.first { $0.lowerBound <= seg.lowerBound + EditMath.epsilon && $0.upperBound >= seg.upperBound - EditMath.epsilon }
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSColor(white: 0.2, alpha: 1).setFill()
        shape.fill()
        if let ctx = NSGraphicsContext.current?.cgContext, let first = model.thumbnails.first {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let aspect = CGFloat(first.image.width) / CGFloat(max(first.image.height, 1))
            let tile = max(20, r.height * aspect)
            let segStart = model.timeline.output(seg.lowerBound)
            var tx = r.minX
            while tx < r.maxX {
                let cell = NSRect(x: tx, y: r.minY, width: tile, height: r.height)
                if cell.maxX >= 0 && cell.minX <= bounds.width {
                    let o = min(max(time(cell.midX), segStart), model.timeline.output(seg.upperBound))
                    if let image = model.thumbnail(at: still?.lowerBound ?? seg.lowerBound + (o - segStart)) {
                        ctx.saveGState()
                        ctx.translateBy(x: 0, y: cell.maxY)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(image, in: CGRect(x: cell.minX, y: 0, width: cell.width, height: cell.height))
                        ctx.restoreGState()
                    }
                }
                tx += tile
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        if still != nil {
            NSColor.black.withAlphaComponent(0.35).setFill()
            shape.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                                        .foregroundColor: NSColor.white.withAlphaComponent(0.9)]
            let text = "Standbild" as NSString
            let size = text.size(withAttributes: attrs)
            if r.width > size.width + 12 {
                let box = NSRect(x: max(r.minX, 0) + 6, y: r.minY + 5, width: size.width + 10, height: size.height + 2)
                NSColor.black.withAlphaComponent(0.6).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                text.draw(at: NSPoint(x: box.minX + 5, y: box.minY + 1), withAttributes: attrs)
            }
        }
        NSColor.white.withAlphaComponent(0.22).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    @MainActor private func drawAudio(_ seg: ClosedRange<Double>, source s: VideoEditModel.Source, in lane: NSRect) {
        let r = segmentRect(seg, in: lane)
        guard r.maxX >= 0, r.minX <= bounds.width else { return }
        let color = TimelineMetrics.color(for: s)
        let off = s.volume <= 0.001
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        color.withAlphaComponent(off ? 0.06 : 0.16).setFill()
        shape.fill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        // Wellenform: je zwei Punkte ein Balken, Höhe nach Lautstärke in dB wie in der Aufnahme-Leiste
        if let wave = model.waves[s.id], !wave.isEmpty {
            let rate = model.waveRate
            let segStart = model.timeline.output(seg.lowerBound)
            let bars = NSBezierPath()
            var px = max(r.minX, 0)
            let end = min(r.maxX, bounds.width)
            let half = r.height / 2 - 4
            while px < end {
                let s0 = seg.lowerBound + time(px) - segStart, s1 = seg.lowerBound + time(px + 2) - segStart
                let i0 = max(0, Int(s0 * rate)), i1 = min(wave.count - 1, max(i0, Int(s1 * rate)))
                var peak: Float = 0
                if i0 <= i1 { for i in i0...i1 { peak = max(peak, wave[i]) } }
                let h = max(0.5, half * LevelWave.height(peak))
                bars.appendRect(NSRect(x: px, y: r.midY - h, width: 1.4, height: 2 * h))
                px += 2
            }
            color.withAlphaComponent(off ? 0.3 : 0.9).setFill()
            bars.fill()
        }
        // stille Stellen: grau abgedeckt, gestrichelte Mittellinie
        for m in model.state.muted[s.id] ?? [] {
            let lo = max(m.lowerBound, seg.lowerBound), hi = min(m.upperBound, seg.upperBound)
            guard hi - lo > EditMath.epsilon else { continue }
            let mr = segmentRect(lo...hi, in: lane).insetBy(dx: -1, dy: 0)
            NSColor(white: 0.13, alpha: 0.94).setFill()
            mr.fill()
            let line = NSBezierPath()
            line.move(to: NSPoint(x: mr.minX, y: mr.midY))
            line.line(to: NSPoint(x: mr.maxX, y: mr.midY))
            line.setLineDash([4, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.3).setStroke()
            line.stroke()
            if mr.width > 50 {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                                            .foregroundColor: NSColor.white.withAlphaComponent(0.5)]
                let text = "still" as NSString
                let size = text.size(withAttributes: attrs)
                NSColor(white: 0.13, alpha: 1).setFill()
                NSRect(x: mr.midX - size.width / 2 - 4, y: mr.midY - size.height / 2, width: size.width + 8, height: size.height).fill()
                text.draw(at: NSPoint(x: mr.midX - size.width / 2, y: mr.midY - size.height / 2), withAttributes: attrs)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        color.withAlphaComponent(off ? 0.2 : 0.5).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    @MainActor private func drawSelection() {
        guard let sel = model.selection else { return }
        // nur die angeklickte Spur
        for i in model.lanes.firstIndex(of: sel.lane).map({ [$0] }) ?? [] {
            let r = segmentRect(sel.range, in: laneRect(i)).insetBy(dx: -1, dy: -1)
            let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
            NSColor.systemYellow.withAlphaComponent(0.14).setFill()
            path.fill()
            NSColor.systemYellow.setStroke()
            path.lineWidth = 2.5
            path.stroke()
        }
    }

    @MainActor private func drawPlayhead() {
        let px = x(model.current)
        guard px >= -2, px <= bounds.width + 2 else { return }
        let red = NSColor.systemRed
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSRect(x: px - 1.5, y: 4, width: 3, height: bounds.height - 4).fill()
        red.setFill()
        NSRect(x: px - 1, y: 4, width: 2, height: bounds.height - 4).fill()
        // Griff oben im Lineal
        let knob = NSBezierPath()
        knob.move(to: NSPoint(x: px - 6, y: 2))
        knob.line(to: NSPoint(x: px + 6, y: 2))
        knob.line(to: NSPoint(x: px + 6, y: 11))
        knob.line(to: NSPoint(x: px, y: 17))
        knob.line(to: NSPoint(x: px - 6, y: 11))
        knob.close()
        knob.fill()
    }

    // MARK: Maus

    override func mouseMoved(with event: NSEvent) {
        hoverX = convert(event.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverX = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard model.loaded else { return }
            let p = convert(event.locationInWindow, from: nil)
            let t = time(p.x)
            scrubbing = true
            model.seek(to: t)
            if p.y > TimelineMetrics.ruler, let lane = lane(at: p.y) {
                model.select(lane: lane, at: t)
            } else if p.y > TimelineMetrics.ruler {
                model.selection = nil
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard scrubbing else { return }
            let p = convert(event.locationInWindow, from: nil)
            hoverX = p.x
            model.seek(to: time(p.x))
        }
    }

    override func mouseUp(with event: NSEvent) {
        scrubbing = false
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        MainActor.assumeIsolated {
            let p = convert(event.locationInWindow, from: nil)
            if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                setZoom(model.zoom * exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), anchorX: p.x)
                return
            }
            let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            offset -= d * (event.hasPreciseScrollingDeltas ? 1 : 10)
            clampOffset()
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        MainActor.assumeIsolated {
            setZoom(model.zoom * (1 + Double(event.magnification)), anchorX: convert(event.locationInWindow, from: nil).x)
        }
    }

    /// Rechtsklick: Teil auswählen und Schneiden/Löschen anbieten
    override func menu(for event: NSEvent) -> NSMenu? {
        MainActor.assumeIsolated {
            guard model.loaded else { return nil }
            let p = convert(event.locationInWindow, from: nil)
            let t = time(p.x)
            model.seek(to: t)
            if let lane = lane(at: p.y) { model.select(lane: lane, at: t) }
            let menu = NSMenu()
            menu.addItem(TimelineMenuItem("Hier schneiden", key: "s") { [weak self] in self?.model.cut() })
            if model.selectionIsMuted {
                menu.addItem(TimelineMenuItem("Ton zurückholen") { [weak self] in self?.model.restoreSelection() })
            } else if let sel = model.selection {
                let title = sel.isVideo ? "Teil löschen (Bild und Ton)" : "Nur hier diesen Ton entfernen"
                menu.addItem(TimelineMenuItem(title, key: "\u{8}") { [weak self] in self?.model.deleteSelection() })
                if sel.isVideo {
                    if model.selectionIsFrozen {
                        menu.addItem(TimelineMenuItem("Bild zurückholen", key: "f") { [weak self] in self?.model.restoreSelection() })
                    } else {
                        menu.addItem(TimelineMenuItem("Standbild (Ton läuft weiter)", key: "f") { [weak self] in self?.model.freezeSelection() })
                    }
                }
            }
            return menu
        }
    }
}

/// Menüeintrag mit Aktion als Closure
final class TimelineMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = []
        target = self
    }
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
