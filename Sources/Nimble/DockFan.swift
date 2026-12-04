import AppKit

/// Anordnungen eines Fächer-Docks
enum FanArrangement: Equatable {
    case row(horizontal: Bool)      // aufgefächert in einer Reihe
    case pile(horizontal: Bool)     // eingeklappt als Stapel
    case single                     // eingeklappt zu einem neutralen Symbol
    case radial                     // rund um die Mitte aufgefächert
}

/// Ergebnis einer Layout-Berechnung
struct FanLayout {
    var size: NSSize
    var frames: [NSRect]
    var rotations: [CGFloat]
    var alphas: [CGFloat]
    var handleFrame: NSRect
    var handleAlpha: CGFloat
    /// Rechteck der Hintergrundplatte (Magnet: das Fenster hat Platz für die wachsenden Symbole)
    var plate: NSRect? = nil
    /// Kreis: Mittelpunkt (= Mitte des Knopfs), Radius, Startwinkel und Winkelabstand jedes Symbols davon
    var center: NSPoint = .zero
    var radius: CGFloat = 0
    var arcStart: CGFloat = -.pi / 2
    var arcOffsets: [CGFloat] = []
}

/// Ausschnitt eines Kreises: Am Bildschirmrand fächert ein Kreis nur als Halb- oder Viertelkreis auf
struct FanArc {
    var start: CGFloat      // Winkel am einen Ende (Bogenmaß, y nach unten)
    var span: CGFloat       // Öffnung bis zum anderen Ende
    /// Reihenfolge so, dass sie sich wie Text liest: von oben nach unten bzw. von links nach rechts
    var reversed: Bool

    init(start: CGFloat, span: CGFloat) {
        self.start = start
        self.span = span
        let a = start, b = start + span
        reversed = cos(b) + sin(b) < cos(a) + sin(a) - 0.01
    }
}

/// Hält dieselben Symbole in allen Anordnungen – so können sie weich von einer in die andere gleiten.
final class FanView: NSView {
    private(set) var entries: [NSView] = []
    let handle = DockHandleView(frame: .zero)
    private(set) var arrangement: FanArrangement = .row(horizontal: true)

    var iconSize: CGFloat = 48
    var spacing: CGFloat = 6
    var padding: CGFloat = 6
    /// Kreis-Radius, 0 = automatisch
    var radiusOverride: CGFloat = 0
    /// nil = voller Kreis, sonst nur dieser Bogen (am Bildschirmrand)
    var arc: FanArc?
    /// Größe des Knopfs (eingeklappt und in der Kreismitte), 1 = Standard
    var knobScale: CGFloat = 1

    private var settled: FanLayout?
    private var settledOffset = NSPoint.zero
    private var hovered: IconView?
    private let nameLabel = NSTextField(labelWithString: "")
    private let namePill = NSView()
    private var trackingArea: NSTrackingArea?
    /// Magnet-Effekt: größter Faktor (0 = aus) und Wachsrichtung
    var magnify: CGFloat = 0
    /// waagerecht: nach oben wachsen, senkrecht: nach links wachsen
    var growTowardStart = true
    private var magnifying = false
    private var magnifyActive: Bool { magnify > 1.01 && isLinear }
    private var magnifyLift: CGFloat { iconSize * 0.14 }
    private var magnifyAlong: CGFloat { iconSize * (magnify - 1) * 2.0 }
    private var magnifyPerp: CGFloat { iconSize * (magnify - 1) + magnifyLift }
    private var clearHoverTask: Task<Void, Never>?
    /// Zusammengeklappt liegt am Ende (rechts/unten): dann liegt das letzte Symbol oben auf dem Stapel
    var anchorEnd = false {
        didSet { orderSubviewsForPile() }
    }
    /// Name des Docks unter dem zusammengeklappten Stapel/Knopf (nil = nicht anzeigen)
    var title: String? {
        didSet {
            titleLabel.stringValue = title ?? ""
        }
    }
    private let titleLabel = NSTextField(labelWithString: "")
    private let titleHeight: CGFloat = 16

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    var isLinear: Bool {
        if case .row = arrangement { return true }
        return false
    }

    convenience init(entries: [NSView], iconSize: CGFloat, spacing: CGFloat, padding: CGFloat) {
        self.init(frame: .zero)
        wantsLayer = true
        self.iconSize = iconSize
        self.spacing = spacing
        self.padding = padding
        self.entries = entries
        addSubview(handle)
        namePill.wantsLayer = true
        namePill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        namePill.alphaValue = 0
        addSubview(namePill)
        nameLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingTail
        namePill.addSubview(nameLabel)
        titleLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alphaValue = 0
        addSubview(titleLabel)
        // in umgekehrter Reihenfolge einfügen: das erste Symbol liegt beim Stapel obenauf
        for view in entries.reversed() {
            view.removeConstraints(view.constraints)
            view.translatesAutoresizingMaskIntoConstraints = true
            view.wantsLayer = true
            addSubview(view)
        }
        orderSubviewsForPile()
    }

    /// Reihenfolge der Ebenen: Was beim Stapel oben liegen soll, kommt zuletzt
    private func orderSubviewsForPile() {
        let ordered = anchorEnd ? entries : Array(entries.reversed())
        for view in ordered {
            view.removeFromSuperview()
            addSubview(view, positioned: .below, relativeTo: namePill)
        }
    }

    // MARK: Maus im Kreis: Auswahl über den Winkel (stabil, kein Hin- und Herspringen)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if magnifyActive { magnifyMove(event, animated: !magnifying); return }
        if hoverLine { lineMouseMoved(event); return }
        guard isRadial, let layout = settled else { return }
        let p = convert(event.locationInWindow, from: nil)
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        let distance = hypot(p.x - center.x, p.y - center.y)
        let icons = iconIndices
        guard !icons.isEmpty, layout.arcOffsets.count == icons.count else { return }
        // In der Mitte nichts auswählen – dort steht der Name
        if distance < iconSize * 0.55 { scheduleClearHover(); return }
        // das Symbol, dessen Winkel dem der Maus am nächsten liegt (auch beim Halbkreis)
        let angle = atan2(p.y - center.y, p.x - center.x)
        var rank = 0, best = CGFloat.greatestFiniteMagnitude
        for (r, offset) in layout.arcOffsets.enumerated() {
            var d = abs(angle - (layout.arcStart + offset)).truncatingRemainder(dividingBy: 2 * .pi)
            d = min(d, 2 * .pi - d)
            if d < best { best = d; rank = r }
        }
        if let icon = entries[icons[rank]] as? IconView, icon !== hovered {
            setHovered(icon)
        } else {
            clearHoverTask?.cancel()
        }
    }

    /// Leiste: das Symbol, dessen Mitte entlang der Reihe der Maus am nächsten liegt
    private func lineMouseMoved(_ event: NSEvent) {
        guard case .row(let horizontal) = arrangement, let layout = settled else { return }
        let p = convert(event.locationInWindow, from: nil)
        var best: IconView?, bestDistance = CGFloat.greatestFiniteMagnitude
        for (i, view) in entries.enumerated() {
            guard let icon = view as? IconView, i < layout.frames.count else { continue }
            let f = layout.frames[i].offsetBy(dx: settledOffset.x, dy: settledOffset.y)
            let d = horizontal ? abs(p.x - f.midX) : abs(p.y - f.midY)
            if d < bestDistance { bestDistance = d; best = icon }
        }
        if let best, best !== hovered { setHovered(best) } else { clearHoverTask?.cancel() }
    }

    override func mouseExited(with event: NSEvent) {
        if isRadial || hoverLine { scheduleClearHover() }
        if magnifyActive { magnifyReset() }
    }

    // MARK: Magnet-Effekt

    // Weich: Zielwerte werden pro Bildschirmbild nur ein Stück weit angesteuert (wie eine Feder)
    private var magnifyTarget: CGFloat?
    private var magnifyCurrent: [NSRect] = []
    private var magnifyTimer: Timer?

    private func magnifyMove(_ event: NSEvent, animated: Bool) {
        guard case .row(let horizontal) = arrangement else { return }
        let p = convert(event.locationInWindow, from: nil)
        magnifyTarget = horizontal ? p.x : p.y
        startMagnifyTimer()
    }

    private func magnifyReset() {
        magnifyTarget = nil
        startMagnifyTimer()
    }

    private func startMagnifyTimer() {
        magnifying = true
        if magnifyCurrent.count != entries.count { magnifyCurrent = entries.map(\.frame) }
        guard magnifyTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.magnifyStep() }
        }
        RunLoop.main.add(timer, forMode: .common)
        magnifyTimer = timer
    }

    private func magnifyStep() {
        guard let layout = settled, case .row(let horizontal) = arrangement, magnifyCurrent.count == entries.count else {
            magnifyTimer?.invalidate(); magnifyTimer = nil; return
        }
        let target = magnifyFrames(layout: layout, horizontal: horizontal, mouse: magnifyTarget)
        let k: CGFloat = 0.2
        var moving = false
        for i in entries.indices {
            let c = magnifyCurrent[i], t = target[i]
            let n = NSRect(x: c.minX + (t.minX - c.minX) * k, y: c.minY + (t.minY - c.minY) * k,
                           width: c.width + (t.width - c.width) * k, height: c.height + (t.height - c.height) * k)
            if abs(n.minX - t.minX) + abs(n.minY - t.minY) + abs(n.width - t.width) > 0.15 { moving = true }
            magnifyCurrent[i] = moving ? n : n
            entries[i].frame = n
        }
        if !moving {
            for i in entries.indices { entries[i].frame = target[i]; magnifyCurrent[i] = target[i] }
            if magnifyTarget == nil {
                magnifying = false
                magnifyCurrent = []
            }
            magnifyTimer?.invalidate()
            magnifyTimer = nil
        }
    }

    private func magnifyFrames(layout: FanLayout, horizontal: Bool, mouse: CGFloat?) -> [NSRect] {
        let base = entries.indices.map { layout.frames[$0].offsetBy(dx: settledOffset.x, dy: settledOffset.y) }
        guard let m = mouse else { return base }
        let sigma = iconSize * 1.25
        var growth = Array(repeating: CGFloat(0), count: entries.count)
        var falloff = Array(repeating: CGFloat(0), count: entries.count)
        for i in entries.indices where entries[i] is IconView {
            let c = horizontal ? base[i].midX : base[i].midY
            let d = (c - m) / sigma
            let f = exp(-d * d)
            falloff[i] = f < 0.01 ? 0 : f
            growth[i] = iconSize * (magnify - 1) * falloff[i]
        }
        let total = growth.reduce(0, +)
        let centers = entries.indices.filter { entries[$0] is IconView }.map { horizontal ? base[$0].midX : base[$0].midY }
        let first = centers.first ?? 0, last = centers.last ?? 1
        let t = last > first ? max(0, min(1, (m - first) / (last - first))) : 0.5
        var before: CGFloat = 0
        var frames: [NSRect] = []
        for i in entries.indices {
            var f = base[i]
            let shift = before + growth[i] / 2 - total * t
            before += growth[i]
            if entries[i] is IconView {
                let side = iconSize + growth[i]
                let lift = magnifyLift * falloff[i]
                let h = side + IconView.dotSpace
                if horizontal {
                    let cx = f.midX + shift
                    let y = growTowardStart ? f.maxY - h - lift : f.minY + lift
                    f = NSRect(x: cx - side / 2, y: y, width: side, height: h)
                } else {
                    let cy = f.midY + shift
                    let x = growTowardStart ? f.maxX - side - lift : f.minX + lift
                    f = NSRect(x: x, y: cy - h / 2, width: side, height: h)
                }
            } else {
                f = horizontal ? f.offsetBy(dx: shift, dy: 0) : f.offsetBy(dx: 0, dy: shift)
            }
            frames.append(f)
        }
        return frames
    }

    private func scheduleClearHover() {
        guard hovered != nil else { return }
        clearHoverTask?.cancel()
        clearHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let self, !Task.isCancelled else { return }
            self.setHovered(nil)
        }
    }

    // MARK: Hervorheben im Kreis

    private var isRadial: Bool { arrangement == .radial }
    /// Leiste ohne Magnet-Effekt: das Symbol unter der Maus hebt sich leicht ab
    private var hoverLine: Bool { isLinear && !magnifyActive }

    private func setHovered(_ icon: IconView?) {
        clearHoverTask?.cancel()
        if hoverLine { setLineHovered(icon); return }
        guard isRadial, let layout = settled else { return }
        hovered = icon
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        if let item = icon?.item {
            nameLabel.stringValue = item.name
            let font = nameLabel.font ?? .systemFont(ofSize: 11)
            let textWidth = (item.name as NSString).size(withAttributes: [.font: font]).width
            let maxW = max(70, layout.size.width - iconSize * 2.4)
            let w = min(textWidth + 20, maxW)
            namePill.frame = NSRect(x: center.x - w / 2, y: center.y - 11, width: w, height: 22)
            namePill.layer?.cornerRadius = 11
            nameLabel.frame = NSRect(x: 8, y: 3, width: w - 16, height: 16)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            for (i, view) in entries.enumerated() {
                let base = layout.frames[i].offsetBy(dx: settledOffset.x, dy: settledOffset.y)
                var target = base
                if view === hovered {
                    // größer und ein Stück nach außen
                    let dx = base.midX - center.x, dy = base.midY - center.y
                    let len = max(hypot(dx, dy), 1)
                    let grow = iconSize * 0.16
                    target = base.insetBy(dx: -grow, dy: -grow * (base.height / base.width))
                        .offsetBy(dx: dx / len * 7, dy: dy / len * 7)
                }
                view.animator().frame = target
            }
            handle.animator().alphaValue = hovered == nil ? layout.handleAlpha : 0
            namePill.animator().alphaValue = 0          // kein Name mehr in der Kreismitte
        }
    }

    /// Leiste: etwas größer und ein Stück zur freien Seite (weg vom Bildschirmrand) – wie im Kreis,
    /// nur kleiner, damit das Symbol im Rand der Leiste bleibt
    private func setLineHovered(_ icon: IconView?) {
        guard case .row(let horizontal) = arrangement, let layout = settled else { return }
        hovered = icon
        let grow = iconSize * 0.06
        // so weit, dass das vergrößerte Symbol noch im Rand der Leiste bleibt
        let lift: CGFloat = max(1, min(4, padding - grow * 1.2))
        let shift = growTowardStart ? -lift : lift
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            for (i, view) in entries.enumerated() where i < layout.frames.count {
                let base = layout.frames[i].offsetBy(dx: settledOffset.x, dy: settledOffset.y)
                var target = base
                if view === hovered {
                    target = base.insetBy(dx: -grow, dy: -grow * (base.height / base.width))
                        .offsetBy(dx: horizontal ? 0 : shift, dy: horizontal ? shift : 0)
                }
                view.animator().frame = target
            }
        }
    }

    /// Einfügeposition im Kreis: Winkel der Maus um die Mitte → Platz zwischen den Symbolen
    func radialInsertion(at point: NSPoint) -> (index: Int, marker: NSPoint)? {
        guard isRadial, let layout = settled else { return nil }
        let icons = iconIndices
        let offsets = layout.arcOffsets
        guard offsets.count == icons.count else { return nil }
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        var m = (atan2(point.y - center.y, point.x - center.x) - layout.arcStart).truncatingRemainder(dividingBy: 2 * .pi)
        if m < 0 { m += 2 * .pi }
        // Umgekehrter Bogen: gespiegelt rechnen, dann steigen die Winkel wieder mit dem Rang
        let flip = arc?.reversed == true
        let span = arc?.span ?? 2 * .pi
        let ordered = flip ? offsets.map { span - $0 } : offsets
        // Rang = Anzahl der Symbole, deren Winkel vor der Maus liegt
        var rank = ordered.filter { $0 < (flip ? span - m : m) }.count
        if let arc, m > arc.span {
            // außerhalb des Bogens: an das nähere Ende
            let nearStart = m > arc.span + (2 * .pi - arc.span) / 2
            rank = nearStart != flip ? 0 : icons.count
        }
        let index = rank < icons.count ? icons[rank] : entries.count
        // Markierung genau zwischen den beiden Nachbarn
        let gap: CGFloat = ordered.count > 1 ? ordered[1] - ordered[0] : .pi / 4
        var markerOffset: CGFloat
        if ordered.isEmpty { markerOffset = 0 }
        else if rank == 0 { markerOffset = ordered[0] - gap / 2 }
        else if rank >= ordered.count { markerOffset = ordered[ordered.count - 1] + gap / 2 }
        else { markerOffset = (ordered[rank - 1] + ordered[rank]) / 2 }
        if flip { markerOffset = span - markerOffset }
        let a = layout.arcStart + markerOffset
        let marker = NSPoint(x: center.x + cos(a) * layout.radius, y: center.y + sin(a) * layout.radius)
        return (index, marker)
    }

    private func radius(for count: Int) -> CGFloat {
        let gap = iconSize + spacing + 4
        if let arc, count > 1 {
            let span = max(arc.span, 0.3)
            if radiusOverride > 0 {
                // Eigene Kreisgröße gilt auch am Rand. Die Symbole rücken dabei zusammen,
                // überlappen sich aber höchstens um ein Viertel.
                return max(radiusOverride, CGFloat(count - 1) * iconSize * 0.75 / span)
            }
            // automatisch: lieber größer als enger – die Symbole behalten ihren Abstand
            return max(iconSize * 0.95, knobRoom, CGFloat(count - 1) * gap / span)
        }
        if radiusOverride > 0 { return radiusOverride }
        return max(iconSize * 0.95, knobRoom, CGFloat(max(count, 1)) * gap / (2 * .pi))
    }

    /// Knopf in der Mitte des offenen Kreises
    private var radialKnob: CGFloat { max(16, max(22, iconSize * 0.5) * knobScale) }
    /// automatische Kreisgröße: so weit, dass ein großer Knopf nicht an die Symbole stößt
    private var knobRoom: CGFloat { (radialKnob + iconSize) / 2 + 4 }

    private func entrySize(_ view: NSView, horizontal: Bool) -> NSSize {
        if view is SeparatorView {
            return horizontal ? NSSize(width: 9, height: iconSize) : NSSize(width: iconSize, height: 9)
        }
        return IconView.cellSize(iconSize)
    }

    private var iconIndices: [Int] {
        entries.indices.filter { !(entries[$0] is SeparatorView) }
    }

    /// Größe und Positionen für eine Anordnung
    func layout(for arrangement: FanArrangement) -> FanLayout {
        let n = entries.count
        var frames = Array(repeating: NSRect.zero, count: n)
        var rotations = Array(repeating: CGFloat(0), count: n)
        var alphas = Array(repeating: CGFloat(1), count: n)
        let cellH = IconView.cellSize(iconSize).height

        switch arrangement {
        case .row(let horizontal):
            var x = padding, y = padding
            var maxW: CGFloat = 0, maxH: CGFloat = 0
            for (i, view) in entries.enumerated() {
                let s = entrySize(view, horizontal: horizontal)
                if horizontal {
                    frames[i] = NSRect(x: x, y: padding + (cellH - s.height) / 2 * (view is SeparatorView ? 0 : 1), width: s.width, height: s.height)
                    x += s.width + spacing
                    maxH = max(maxH, s.height)
                } else {
                    frames[i] = NSRect(x: padding + (iconSize - s.width) / 2, y: y, width: s.width, height: s.height)
                    y += s.height + spacing
                    maxW = max(maxW, s.width)
                }
            }
            let size = horizontal
                ? NSSize(width: max(x - spacing, padding) + padding, height: max(maxH, cellH) + padding * 2)
                : NSSize(width: max(maxW, iconSize) + padding * 2, height: max(y - spacing, padding) + padding)
            let handleFrame = NSRect(x: padding, y: padding, width: iconSize, height: iconSize)
            if magnify > 1.01 {
                // Platz für die wachsenden Symbole: entlang der Reihe auf beiden Seiten, quer nur zur Wachsrichtung
                let along = magnifyAlong, perp = magnifyPerp
                let dx = horizontal ? along : (growTowardStart ? perp : 0)
                let dy = horizontal ? (growTowardStart ? perp : 0) : along
                let moved = frames.map { $0.offsetBy(dx: dx, dy: dy) }
                let full = horizontal
                    ? NSSize(width: size.width + along * 2, height: size.height + perp)
                    : NSSize(width: size.width + perp, height: size.height + along * 2)
                var l = FanLayout(size: full, frames: moved, rotations: rotations, alphas: alphas,
                                  handleFrame: handleFrame.offsetBy(dx: dx, dy: dy), handleAlpha: 0)
                l.plate = NSRect(x: dx, y: dy, width: size.width, height: size.height)
                return l
            }
            return FanLayout(size: size, frames: frames, rotations: rotations, alphas: alphas,
                             handleFrame: handleFrame, handleAlpha: 0)

        case .pile(let horizontal):
            let icons = iconIndices
            let k = min(4, icons.count)
            let offset = iconSize * 0.16
            let tilt: [CGFloat] = [-8, 6, -4, 9]
            let spread = offset * CGFloat(max(k - 1, 0))
            let width = padding * 2 + iconSize + (horizontal ? spread : 0) + iconSize * 0.12
            let height = padding * 2 + cellH + (horizontal ? 0 : spread) + iconSize * 0.08 + (title != nil ? titleHeight : 0)
            for (i, _) in entries.enumerated() { alphas[i] = 0 }
            // Liegt der Stapel am Ende (am Bildschirmrand), liegt die oberste Karte außen und die übrigen
            // schauen zur freien Seite heraus – beim Auffächern gleiten sie darunter hervor, nichts kreuzt sich.
            let pileOrder = anchorEnd ? Array(icons.reversed()) : icons
            for (rank, idx) in pileOrder.enumerated() {
                let r = CGFloat(min(rank, max(k - 1, 0)))
                let along = anchorEnd ? spread - offset * r : offset * r
                let baseX = padding + iconSize * (anchorEnd && horizontal ? 0.12 : 0.06)
                let baseY = padding + iconSize * (anchorEnd && !horizontal ? 0.08 : 0.04)
                frames[idx] = NSRect(x: baseX + (horizontal ? along : 0),
                                     y: baseY + (horizontal ? 0 : along),
                                     width: iconSize, height: cellH)
                rotations[idx] = rank < k ? tilt[rank % tilt.count] : 0
                alphas[idx] = rank < k ? 1 : 0
            }
            for i in entries.indices where entries[i] is SeparatorView {
                frames[i] = NSRect(x: padding, y: padding, width: 1, height: 1)
            }
            return FanLayout(size: NSSize(width: width, height: height), frames: frames, rotations: rotations,
                             alphas: alphas, handleFrame: NSRect(x: padding, y: padding, width: iconSize, height: iconSize),
                             handleAlpha: 0)

        case .single:
            let h = max(18, max(26, iconSize * 0.72) * knobScale)
            let titleExtra: CGFloat = title != nil ? titleHeight : 0
            let size = NSSize(width: max(h + padding * 2, title != nil ? 70 : 0), height: h + padding * 2 + titleExtra)
            let center = NSPoint(x: size.width / 2, y: padding + h / 2)
            for i in entries.indices {
                let s = entrySize(entries[i], horizontal: true)
                frames[i] = NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
                alphas[i] = 0
                rotations[i] = 0
            }
            return FanLayout(size: size, frames: frames, rotations: rotations, alphas: alphas,
                             handleFrame: NSRect(x: center.x - h / 2, y: padding, width: h, height: h), handleAlpha: 1)

        case .radial:
            let icons = iconIndices
            let count = max(icons.count, 1)
            let radius = self.radius(for: icons.count)
            let start = arc?.start ?? -.pi / 2
            // voller Kreis: oben beginnen, im Uhrzeigersinn. Bogen: erstes und letztes Symbol an den Enden.
            let offsets: [CGFloat] = icons.indices.map { rank in
                guard let arc else { return 2 * .pi * CGFloat(rank) / CGFloat(count) }
                guard icons.count > 1 else { return arc.span / 2 }
                let r = arc.reversed ? icons.count - 1 - rank : rank
                return arc.span * CGFloat(r) / CGFloat(icons.count - 1)
            }
            // Knopf in der Mitte: nie so groß, dass er an die Symbole im Kreis stößt (eigene Kreisgröße)
            let h = min(radialKnob, max(16, radius * 2 - iconSize - 8))
            // erst um den Mittelpunkt (0,0) rechnen, dann so verschieben, dass alles im Fenster liegt
            let iconRects = offsets.map { o -> NSRect in
                let a = start + o
                return NSRect(x: cos(a) * radius - iconSize / 2, y: sin(a) * radius - cellH / 2, width: iconSize, height: cellH)
            }
            let handleRect = NSRect(x: -h / 2, y: -h / 2, width: h, height: h)
            let box: NSRect
            if arc == nil {
                let half = radius + iconSize / 2 + IconView.dotSpace + padding
                box = NSRect(x: -half, y: -half, width: half * 2, height: half * 2)
            } else {
                // eng um den Bogen, mit Luft für das vergrößerte Symbol unter der Maus
                let room = iconSize * 0.2 + padding
                box = iconRects.reduce(handleRect.insetBy(dx: -padding, dy: -padding)) { $0.union($1) }
                    .insetBy(dx: -room, dy: -room)
            }
            let center = NSPoint(x: -box.minX, y: -box.minY)
            for i in entries.indices {
                let s = entrySize(entries[i], horizontal: true)
                frames[i] = NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
                alphas[i] = 0
            }
            for (rank, idx) in icons.enumerated() {
                frames[idx] = iconRects[rank].offsetBy(dx: center.x, dy: center.y)
                alphas[idx] = 1
            }
            var l = FanLayout(size: box.size, frames: frames, rotations: rotations, alphas: alphas,
                              handleFrame: handleRect.offsetBy(dx: center.x, dy: center.y), handleAlpha: 0.9)
            l.center = center
            l.radius = radius
            l.arcStart = start
            l.arcOffsets = offsets
            return l
        }
    }

    /// Wendet eine Anordnung an. `offset` verschiebt alles (für Animationen in einem größeren Fenster).
    /// Längste zusätzliche Verzögerung beim gestaffelten Aus-/Einrollen
    static let maxStagger: TimeInterval = 0     // alle Symbole bewegen sich gleichzeitig – ruhiger

    func apply(_ arrangement: FanArrangement, offset: NSPoint = .zero, animated: Bool, duration: TimeInterval = 0.28) {
        let previous = self.arrangement
        self.arrangement = arrangement
        let l = layout(for: arrangement)
        settled = l
        settledOffset = offset
        hovered = nil
        magnifying = false
        magnifyTarget = nil
        magnifyCurrent = []
        magnifyTimer?.invalidate()
        magnifyTimer = nil
        namePill.alphaValue = 0

        // Mode für die Symbole: zusammengeklappt → Ziehen bewegt das Dock, Klick klappt auf
        let collapsed: Bool
        switch arrangement {
        case .pile, .single: collapsed = true
        default: collapsed = false
        }
        for case let icon as IconView in entries { icon.collapsedMode = collapsed }

        // Aus dem Stapel heraus (oder hinein): nacheinander, beginnend am Ankerende
        var delays = Array(repeating: TimeInterval(0), count: entries.count)
        let isPile: (FanArrangement) -> Bool = { if case .pile = $0 { return true } else { return false } }
        if animated, isPile(previous) != isPile(arrangement), case .row = (isPile(arrangement) ? previous : arrangement) {
            let order = anchorEnd ? Array(entries.indices.reversed()) : Array(entries.indices)
            let step = Self.maxStagger / Double(max(order.count - 1, 1))
            for (rank, idx) in order.enumerated() {
                // Aufklappen: nächstes Symbol zuerst. Zuklappen: entferntestes zuerst.
                delays[idx] = isPile(arrangement) ? Double(order.count - 1 - rank) * step : Double(rank) * step
            }
        }

        let change = {
            for (i, view) in self.entries.enumerated() {
                let f = l.frames[i].offsetBy(dx: offset.x, dy: offset.y)
                if animated && delays[i] > 0 {
                    let alpha = l.alphas[i], tilt = l.rotations[i], delay = delays[i]
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        NSAnimationContext.runAnimationGroup({ ctx in
                            ctx.duration = duration
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.2, 1.0)
                            ctx.allowsImplicitAnimation = true
                            view.animator().frame = f
                            view.animator().alphaValue = alpha
                            (view as? IconView)?.animator().tilt = tilt
                        }, completionHandler: nil)
                    }
                } else if animated {
                    view.animator().frame = f
                    view.animator().alphaValue = l.alphas[i]
                    (view as? IconView)?.animator().tilt = l.rotations[i]
                } else {
                    view.frame = f
                    view.alphaValue = l.alphas[i]
                    (view as? IconView)?.tilt = l.rotations[i]
                }
            }
            let hf = l.handleFrame.offsetBy(dx: offset.x, dy: offset.y)
            let showTitle: Bool
            switch arrangement {
            case .pile, .single: showTitle = self.title != nil
            default: showTitle = false
            }
            let tf = NSRect(x: offset.x + 2, y: offset.y + l.size.height - self.padding - self.titleHeight + 2,
                            width: l.size.width - 4, height: self.titleHeight)
            self.titleLabel.frame = tf
            if animated {
                self.titleLabel.animator().alphaValue = showTitle ? 1 : 0
            } else {
                self.titleLabel.alphaValue = showTitle ? 1 : 0
            }
            if animated {
                self.handle.animator().frame = hf
                self.handle.animator().alphaValue = l.handleAlpha
            } else {
                self.handle.frame = hf
                self.handle.alphaValue = l.handleAlpha
            }
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.2, 1.0)   // sanft an- und auslaufend
                ctx.allowsImplicitAnimation = true
                change()
            }
        } else {
            change()
        }
    }

    /// Alle Symbole unsichtbar in die Mitte setzen (Startpunkt für das runde Aufspringen)
    func burstFromCenter() {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        for view in entries {
            let s = view.frame.size
            view.frame = NSRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
            view.alphaValue = 0
            (view as? IconView)?.tilt = 0
        }
    }

    /// Verschiebt alle Elemente ohne Animation (wenn sich das Fenster unter ihnen verschiebt)
    func shiftAll(by delta: NSPoint) {
        for view in entries {
            view.setFrameOrigin(NSPoint(x: view.frame.origin.x + delta.x, y: view.frame.origin.y + delta.y))
        }
        handle.setFrameOrigin(NSPoint(x: handle.frame.origin.x + delta.x, y: handle.frame.origin.y + delta.y))
    }
}
