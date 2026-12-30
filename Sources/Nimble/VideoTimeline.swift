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
/// In jedem Ton-Teil liegt eine Lautstärke-Linie (Mitte = 100 %): mit der Hand hoch/runter ziehen; die Punkte an
/// ihren Enden nach innen ziehen blendet den Ton dort weich ein bzw. aus.
final class TimelineView: NSView {
    private let model: VideoEditModel
    /// Verschiebung in Punkten (bei Vergrößerung)
    private var offset: CGFloat = 0
    private var lastZoom: Double = 1
    private var hoverX: CGFloat?
    private var scrubbing = false

    /// Was an der Lautstärke-Linie gegriffen wird
    enum LevelPart { case line, fadeIn, fadeOut }
    struct LevelHit {
        let lane: Int
        let level: AudioLevel   // `range` = der Teil der Spur (Originalzeit)
        let part: LevelPart
    }
    /// Linie unter der Maus (hervorgehoben) bzw. gerade gezogen
    private var hoverLevel: LevelHit?
    private var levelDrag: LevelHit?

    /// Balken eines verdeckten Bereichs: Anfang, Ende oder Mitte
    enum CoverPart { case start, end, body }
    private var hoverCover: (id: UUID, part: CoverPart)?
    private var coverDrag: (id: UUID, part: CoverPart)?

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
            let videoSegments = tl.segments(lane: EditState.video)
            for seg in videoSegments { drawVideo(seg, in: videoLane) }
            drawTaps(in: videoLane, segments: videoSegments)
            drawCovers(in: videoLane)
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

    // MARK: Lautstärke-Linie

    /// Bereich, in dem die Linie liegt: unten 0 %, Mitte 100 %, oben 400 %
    private func levelArea(_ r: NSRect) -> NSRect { r.insetBy(dx: 0, dy: 5) }

    private func levelY(_ gain: Float, in r: NSRect) -> CGFloat {
        let a = levelArea(r)
        return a.maxY - CGFloat(AudioGain.slider(forVolume: gain)) * a.height
    }

    private func gain(atY y: CGFloat, in r: NSRect) -> Float {
        let a = levelArea(r)
        let x = min(max(Double((a.maxY - y) / max(a.height, 1)), 0), 1)
        return abs(x - 0.5) < 0.04 ? 1 : AudioGain.volume(forSlider: x)   // 100 % rastet ein
    }

    /// Punkte der Linie: Anfang, Ende des Einblendens, Anfang des Ausblendens, Ende
    @MainActor private func levelPoints(_ l: AudioLevel, in r: NSRect) -> (NSPoint, NSPoint, NSPoint, NSPoint) {
        let length = model.timeline.output(l.range.upperBound) - model.timeline.output(l.range.lowerBound)
        let (fi, fo) = l.fades(length: length)
        let y = levelY(l.gain, in: r), bottom = levelArea(r).maxY
        let xi = r.minX + CGFloat(fi) * pps, xo = r.maxX - CGFloat(fo) * pps
        return (NSPoint(x: r.minX, y: fi > 0.001 ? bottom : y), NSPoint(x: xi, y: y),
                NSPoint(x: xo, y: y), NSPoint(x: r.maxX, y: fo > 0.001 ? bottom : y))
    }

    /// Lautstärke-Linie oder Blend-Punkt unter `p`?
    @MainActor private func levelHit(at p: NSPoint) -> LevelHit? {
        guard model.loaded, p.y > TimelineMetrics.ruler else { return nil }
        for (i, s) in model.sources.enumerated() {
            let laneR = laneRect(i + 1)
            guard laneR.insetBy(dx: 0, dy: -2).contains(p),
                  let l = model.level(lane: s.id, atSource: model.timeline.source(time(p.x))) else { continue }
            let r = segmentRect(l.range, in: laneR)
            guard r.insetBy(dx: -6, dy: -2).contains(p) else { return nil }
            let (_, fadeIn, fadeOut, _) = levelPoints(l, in: r)
            let grab: CGFloat = 7
            if hypot(p.x - fadeOut.x, p.y - fadeOut.y) <= grab, p.x >= (fadeIn.x + fadeOut.x) / 2 {
                return LevelHit(lane: s.id, level: l, part: .fadeOut)
            }
            if hypot(p.x - fadeIn.x, p.y - fadeIn.y) <= grab { return LevelHit(lane: s.id, level: l, part: .fadeIn) }
            if p.x > fadeIn.x, p.x < fadeOut.x, abs(p.y - fadeIn.y) <= 5 { return LevelHit(lane: s.id, level: l, part: .line) }
            return nil
        }
        return nil
    }

    @MainActor private func drawLevel(_ l: AudioLevel, in r: NSRect, active: Bool) {
        let (a, b, c, d) = levelPoints(l, in: r)
        let changed = !l.isNeutral
        // Ausgeblendete Ecken leicht abdunkeln, damit man den Verlauf sieht
        if b.x > a.x + 0.5 || d.x > c.x + 0.5 {
            let shade = NSBezierPath()
            shade.move(to: NSPoint(x: r.minX, y: r.minY))
            shade.line(to: NSPoint(x: b.x, y: r.minY))
            shade.line(to: b)
            shade.line(to: a)
            shade.line(to: NSPoint(x: r.minX, y: r.maxY))
            shade.close()
            shade.move(to: NSPoint(x: r.maxX, y: r.minY))
            shade.line(to: NSPoint(x: c.x, y: r.minY))
            shade.line(to: c)
            shade.line(to: d)
            shade.line(to: NSPoint(x: r.maxX, y: r.maxY))
            shade.close()
            NSColor.black.withAlphaComponent(0.35).setFill()
            shade.fill()
        }
        let line = NSBezierPath()
        line.move(to: a)
        line.line(to: b)
        line.line(to: c)
        line.line(to: d)
        line.lineWidth = active ? 2 : 1.5
        line.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(active ? 1 : (changed ? 0.85 : 0.45)).setStroke()
        line.stroke()
        if active || l.fadeIn > 0.001 || l.fadeOut > 0.001 {
            for point in [b, c] {
                let dot = NSBezierPath(ovalIn: NSRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7))
                NSColor.white.setFill()
                dot.fill()
                NSColor.black.withAlphaComponent(0.5).setStroke()
                dot.lineWidth = 1
                dot.stroke()
            }
        }
        if abs(l.gain - 1) > 0.001 || active {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                                                        .foregroundColor: NSColor.white]
            let text = Self.percent(l.gain) as NSString
            let size = text.size(withAttributes: attrs)
            let left = max(b.x, 0) + 4
            if c.x - left > size.width + 10 {
                let above = b.y - size.height - 4 >= r.minY
                let box = NSRect(x: left, y: above ? b.y - size.height - 4 : b.y + 3, width: size.width + 8, height: size.height + 1)
                NSColor.black.withAlphaComponent(0.6).setFill()
                NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
                text.draw(at: NSPoint(x: box.minX + 4, y: box.minY), withAttributes: attrs)
            }
        }
    }

    static func percent(_ gain: Float) -> String { "\(Int((gain * 100).rounded())) %" }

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

    /// Gesetzte Fingertipps als kleine Punkte unten in der Bildspur
    @MainActor private func drawTaps(in lane: NSRect, segments: [ClosedRange<Double>]) {
        let color = NSColor(cgColor: model.pointerColor) ?? .systemYellow
        for tap in model.state.taps where segments.contains(where: { $0.contains(tap.t) }) {
            let px = x(model.timeline.output(tap.t))
            guard px >= -6, px <= bounds.width + 6 else { continue }
            let dot = NSBezierPath(ovalIn: NSRect(x: px - 4, y: lane.maxY - 12, width: 8, height: 8))
            color.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.7).setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    // MARK: Balken der verdeckten Bereiche

    /// Balken oben in der Bildspur; überlappende rutschen untereinander (höchstens drei Reihen). Ein Bereich, dessen Zeit
    /// ganz herausgeschnitten ist, hat keinen.
    @MainActor func coverBars(in lane: NSRect) -> [(cover: Cover, rect: NSRect)] {
        var rowEnds: [Double] = []
        var out: [(Cover, NSRect)] = []
        for c in model.state.covers.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let a = model.timeline.output(c.range.lowerBound), b = model.timeline.output(c.range.upperBound)
            guard b - a > 0.001 else { continue }
            let row = rowEnds.firstIndex { $0 <= a + 0.001 } ?? rowEnds.count
            if row < rowEnds.count { rowEnds[row] = b } else { rowEnds.append(b) }
            out.append((c, NSRect(x: x(a), y: lane.minY + 4 + CGFloat(min(row, 2)) * 13, width: max(8, x(b) - x(a)), height: 11)))
        }
        return out
    }

    @MainActor private func drawCovers(in lane: NSRect) {
        for (c, r) in coverBars(in: lane) where r.maxX >= 0 && r.minX <= bounds.width {
            let active = c.id == model.selectedCoverID
            let shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            (c.look == .blur ? NSColor.systemBlue : NSColor.black).withAlphaComponent(active ? 1 : 0.8).setFill()
            shape.fill()
            NSColor.white.withAlphaComponent(active ? 1 : 0.5).setStroke()
            shape.lineWidth = active ? 1.5 : 1
            shape.stroke()
            guard r.width > 22 else { continue }
            NSColor.white.withAlphaComponent(0.85).setFill()
            for gx in [r.minX + 4, r.maxX - 5.5] { NSRect(x: gx, y: r.minY + 3, width: 1.5, height: r.height - 6).fill() }
        }
    }

    @MainActor private func coverHit(at p: NSPoint) -> (id: UUID, part: CoverPart)? {
        guard model.loaded else { return nil }
        for (c, r) in coverBars(in: laneRect(0)).reversed() where r.insetBy(dx: -4, dy: -1).contains(p) {
            let grab = min(8, r.width / 3)
            return (c.id, p.x < r.minX + grab ? .start : (p.x > r.maxX - grab ? .end : .body))
        }
        return nil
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
        var level = model.state.level(lane: s.id, segment: seg)
        level.range = seg
        let segLength = model.timeline.output(seg.upperBound) - model.timeline.output(seg.lowerBound)
        // Wellenform: je zwei Punkte ein Balken, Höhe nach Lautstärke in dB wie in der Aufnahme-Leiste –
        // mit der Lautstärke dieses Teils, so sieht man leiser/lauter und das Ein-/Ausblenden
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
                peak = min(1, peak * level.factor(at: time(px + 1) - segStart, length: segLength))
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
        let active = (levelDrag ?? hoverLevel).map { $0.lane == s.id && $0.level.range == seg } ?? false
        drawLevel(level, in: r, active: active)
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
        MainActor.assumeIsolated {
            let p = convert(event.locationInWindow, from: nil)
            hoverX = p.x
            hoverLevel = levelHit(at: p)
            hoverCover = coverHit(at: p)
            updateCursor()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverX = nil
        hoverLevel = nil
        hoverCover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    /// Hand über der Lautstärke-Linie (geschlossen beim Ziehen), Doppelpfeil über den Blend-Punkten
    private func updateCursor() {
        if let part = (coverDrag ?? hoverCover)?.part {
            (part == .body ? NSCursor.pointingHand : NSCursor.resizeLeftRight).set()
            return
        }
        switch (levelDrag ?? hoverLevel)?.part {
        case .line: (levelDrag != nil ? NSCursor.closedHand : NSCursor.openHand).set()
        case .fadeIn, .fadeOut: NSCursor.resizeLeftRight.set()
        case nil: NSCursor.arrow.set()
        }
    }

    @MainActor private func dragLevel(to p: NSPoint) {
        guard let drag = levelDrag, let i = model.sources.firstIndex(where: { $0.id == drag.lane }) else { return }
        let r = segmentRect(drag.level.range, in: laneRect(i + 1))
        var l = drag.level
        let length = model.timeline.output(l.range.upperBound) - model.timeline.output(l.range.lowerBound)
        switch drag.part {
        case .line:
            l.gain = gain(atY: p.y, in: r)
        case .fadeIn:
            let v = Double(max(0, p.x - r.minX) / pps)
            l.fadeIn = v < 0.05 ? 0 : min(v, length - l.fades(length: length).fadeOut)
        case .fadeOut:
            let v = Double(max(0, r.maxX - p.x) / pps)
            l.fadeOut = v < 0.05 ? 0 : min(v, length - l.fades(length: length).fadeIn)
        }
        levelDrag = LevelHit(lane: drag.lane, level: l, part: drag.part)
        model.updateLevel(l, lane: drag.lane)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard model.loaded else { return }
            let p = convert(event.locationInWindow, from: nil)
            // Balken eines verdeckten Bereichs: Enden ziehen; ein Klick wählt ihn und springt dorthin
            if let hit = coverHit(at: p) {
                if hit.part == .body {
                    model.selectedCoverID = hit.id
                    model.seek(to: time(p.x))
                } else {
                    model.beginCoverEdit(hit.id)
                    coverDrag = hit
                }
                updateCursor()
                needsDisplay = true
                return
            }
            // Lautstärke-Linie: ziehen statt spulen; Doppelklick setzt sie auf 100 % zurück
            if let hit = levelHit(at: p) {
                model.beginLevelEdit(lane: hit.lane, segment: hit.level.range)
                if event.clickCount == 2, hit.part == .line {
                    var l = hit.level
                    l.gain = 1
                    model.updateLevel(l, lane: hit.lane)
                    model.endLevelEdit()
                    hoverLevel = levelHit(at: p)
                    needsDisplay = true
                    return
                }
                levelDrag = hit
                updateCursor()
                needsDisplay = true
                return
            }
            let t = time(p.x)
            scrubbing = true
            model.seek(to: t)
            if p.y > TimelineMetrics.ruler, let lane = lane(at: p.y) {
                model.select(lane: lane, at: t)
            } else if p.y > TimelineMetrics.ruler {
                model.selection = nil
            }
            if p.y > TimelineMetrics.ruler { model.selectedCoverID = nil }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated {
            if let drag = coverDrag {
                let p = convert(event.locationInWindow, from: nil)
                model.updateCover(drag.id, start: drag.part == .start, to: model.timeline.source(time(p.x)))
                needsDisplay = true
                return
            }
            if levelDrag != nil {
                dragLevel(to: convert(event.locationInWindow, from: nil))
                return
            }
            guard scrubbing else { return }
            let p = convert(event.locationInWindow, from: nil)
            hoverX = p.x
            model.seek(to: time(p.x))
        }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated {
            if coverDrag != nil {
                coverDrag = nil
                model.endCoverEdit()
                hoverCover = coverHit(at: convert(event.locationInWindow, from: nil))
                updateCursor()
            }
            if levelDrag != nil {
                levelDrag = nil
                model.endLevelEdit()
                hoverLevel = levelHit(at: convert(event.locationInWindow, from: nil))
                updateCursor()
            }
            scrubbing = false
            needsDisplay = true
        }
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
            if let hit = coverHit(at: p) {
                model.selectedCoverID = hit.id
                let menu = NSMenu()
                menu.addItem(TimelineMenuItem("Unschärfe entfernen", key: "\u{8}") { [weak self] in self?.model.removeCover(hit.id) })
                return menu
            }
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
                if let l = model.selectedLevel {
                    let length = model.timeline.output(l.range.upperBound) - model.timeline.output(l.range.lowerBound)
                    let fade = min(1, length / 3)
                    menu.addItem(.separator())
                    menu.addItem(TimelineMenuItem(l.fadeIn > 0.001 ? "Nicht einblenden" : "Weich einblenden") { [weak self] in
                        self?.model.changeSelectedLevel { $0.fadeIn = $0.fadeIn > 0.001 ? 0 : fade }
                    })
                    menu.addItem(TimelineMenuItem(l.fadeOut > 0.001 ? "Nicht ausblenden" : "Weich ausblenden") { [weak self] in
                        self?.model.changeSelectedLevel { $0.fadeOut = $0.fadeOut > 0.001 ? 0 : fade }
                    })
                    if !l.isNeutral {
                        menu.addItem(TimelineMenuItem("Lautstärke hier zurücksetzen") { [weak self] in
                            self?.model.changeSelectedLevel { $0.gain = 1; $0.fadeIn = 0; $0.fadeOut = 0 }
                        })
                    }
                }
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
