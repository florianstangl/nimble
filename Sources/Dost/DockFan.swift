import AppKit

/// Anordnungen eines Fächer-Docks
enum FanArrangement: Equatable {
    case row(horizontal: Bool)      // aufgefächert in einer Reihe
    case pile(horizontal: Bool)     // eingeklappt als Stapel
    case single                     // eingeklappt zu einem neutralen Symbol
    case radial                     // rund um die Mitte aufgefächert
    case arc(direction: CGFloat)    // als Bogen wie Spielkarten, Richtung in Bogenmaß (0 = rechts, π/2 = oben)
    case rail                       // Kleiderstange: dicke Kacheln von der Seite, unter der Maus drehen sie sich nach vorn
}

/// Ergebnis einer Layout-Berechnung
struct FanLayout {
    var size: NSSize
    var frames: [NSRect]
    var rotations: [CGFloat]
    var alphas: [CGFloat]
    var handleFrame: NSRect
    var handleAlpha: CGFloat
    /// Drehpunkt (Mitte des Kreises bzw. Bogens) in Layout-Koordinaten (y nach unten)
    var pivot: NSPoint? = nil
    /// Drehung um die senkrechte Achse je Eintrag (nur Kleiderstange)
    var turns: [CGFloat]? = nil

    var center: NSPoint { pivot ?? NSPoint(x: size.width / 2, y: size.height / 2) }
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
    var pileStyle: PileStyle = .neat

    private var settled: FanLayout?
    private var settledOffset = NSPoint.zero
    private var hovered: IconView?
    private let nameLabel = NSTextField(labelWithString: "")
    private let namePill = NSView()
    private let railRod = NSView()
    private var railFocus: CGFloat?
    private var trackingArea: NSTrackingArea?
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
        railRod.wantsLayer = true
        railRod.layer?.cornerRadius = 2.5
        railRod.layer?.backgroundColor = NSColor(white: 0.62, alpha: 0.9).cgColor
        railRod.layer?.borderColor = NSColor(white: 0.35, alpha: 0.5).cgColor
        railRod.layer?.borderWidth = 0.5
        railRod.alphaValue = 0
        addSubview(railRod)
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
        if isArc { arcMouseMoved(event); return }
        if isRail { railMouseMoved(event); return }
        guard isRadial, let layout = settled else { return }
        let p = convert(event.locationInWindow, from: nil)
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        let distance = hypot(p.x - center.x, p.y - center.y)
        let icons = iconIndices
        guard !icons.isEmpty else { return }
        // In der Mitte nichts auswählen
        if distance < iconSize * 0.55 { scheduleClearHover(); return }
        var angle = atan2(p.y - center.y, p.x - center.x) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        let step = 2 * .pi / CGFloat(icons.count)
        let rank = Int(((angle + step / 2) / step).rounded(.down)) % icons.count
        if let icon = entries[icons[rank]] as? IconView, icon !== hovered {
            setHovered(icon)
        } else {
            clearHoverTask?.cancel()
        }
    }

    /// Bogen: das nächstgelegene Symbol hebt sich
    private func arcMouseMoved(_ event: NSEvent) {
        guard let layout = settled else { return }
        let p = convert(event.locationInWindow, from: nil)
        var best: (Int, CGFloat)?
        for idx in iconIndices {
            let f = layout.frames[idx].offsetBy(dx: settledOffset.x, dy: settledOffset.y)
            let d = hypot(p.x - f.midX, p.y - f.midY)
            if best == nil || d < best!.1 { best = (idx, d) }
        }
        guard let (idx, d) = best, d < iconSize * 0.95, let icon = entries[idx] as? IconView else {
            scheduleClearHover()
            return
        }
        if icon !== hovered { setHovered(icon) } else { clearHoverTask?.cancel() }
    }

    override func mouseExited(with event: NSEvent) {
        if isRadial || isArc { scheduleClearHover() }
        if isRail { setRailFocus(nil, mouseX: 0) }
    }

    // MARK: Kleiderstange

    private var isRail: Bool { arrangement == .rail }
    static let railRest: CGFloat = 62          // Grad: so hängen die Kacheln in Ruhe
    private var railRodHeight: CGFloat { 5 }
    /// Oberkante der stehenden Kacheln (oben Platz zum Anheben)
    private var railTop: CGFloat { padding + iconSize * 0.14 }
    /// Regalboden direkt unter den Kacheln
    private var shelfY: CGFloat { railTop + iconSize + 1 }

    /// Positionen und Drehungen auf der Stange. `focus` = Rang (auch zwischen zwei Symbolen), nil = alle in Ruhe.
    private func railPlacement(focus: CGFloat?, focusX: CGFloat, width: CGFloat) -> (frames: [Int: NSRect], turns: [Int: CGFloat], leans: [Int: CGFloat]) {
        let icons = iconIndices
        let cellH = iconSize + IconView.dotSpace
        var turns: [Int: CGFloat] = [:]
        var widths: [CGFloat] = []
        for (rank, idx) in icons.enumerated() {
            let t: CGFloat
            if let focus {
                let d = (CGFloat(rank) - focus) / 1.15
                t = -Self.railRest * max(-1, min(1, d))
            } else {
                t = -Self.railRest
            }
            turns[idx] = t
            widths.append(IconProjector.width(side: iconSize, degrees: t) + 2)
        }
        let gap: CGFloat = 1
        var centers = Array(repeating: CGFloat(0), count: icons.count)
        if let focus, !icons.isEmpty {
            let k = max(0, min(icons.count - 1, Int(focus.rounded())))
            centers[k] = focusX
            if k + 1 < icons.count {
                for r in (k + 1)..<icons.count { centers[r] = centers[r - 1] + (widths[r - 1] + widths[r]) / 2 + gap }
            }
            if k > 0 {
                for r in stride(from: k - 1, through: 0, by: -1) { centers[r] = centers[r + 1] - (widths[r + 1] + widths[r]) / 2 - gap }
            }
            // ganz im Fenster halten
            let left = centers[0] - widths[0] / 2, right = centers[icons.count - 1] + widths[icons.count - 1] / 2
            var shift: CGFloat = 0
            if left < padding { shift = padding - left }
            if right + shift > width - padding { shift = (width - padding) - right }
            if right - left > width - padding * 2 { shift = padding - left }
            for r in centers.indices { centers[r] += shift }
        } else {
            let total = widths.reduce(0, +) + gap * CGFloat(max(icons.count - 1, 0))
            var x = anchorEnd ? width - padding - total : padding
            for r in icons.indices {
                centers[r] = x + widths[r] / 2
                x += widths[r] + gap
            }
        }
        var frames: [Int: NSRect] = [:]
        var leans: [Int: CGFloat] = [:]
        for (rank, idx) in icons.enumerated() {
            var lift: CGFloat = 0
            var lean: CGFloat = 0
            if let focus {
                let d = CGFloat(rank) - focus
                // die Platte unter der Maus kippt nach vorn und hebt sich etwas
                if abs(d) < 0.5 { lift = iconSize * 0.1 * (1 - abs(d) * 2) }
                // die Nachbarn fallen leicht zur Seite, weg von der Platte unter der Maus
                if abs(d) >= 0.5 && abs(d) < 3 {
                    lean = (d > 0 ? 1 : -1) * 13 * (1 - (abs(d) - 0.5) / 2.5)
                }
            }
            frames[idx] = NSRect(x: centers[rank] - widths[rank] / 2, y: railTop - lift, width: widths[rank], height: cellH)
            leans[idx] = lean
        }
        return (frames, turns, leans)
    }

    /// Breite der Stange: genug Platz, wenn irgendein Symbol nach vorn gedreht ist
    private func railWidth() -> CGFloat {
        let n = iconIndices.count
        guard n > 0 else { return iconSize + padding * 2 }
        var best: CGFloat = 0
        for f in 0..<n {
            var sum: CGFloat = 0
            for r in 0..<n {
                let d = (CGFloat(r) - CGFloat(f)) / 1.15
                sum += IconProjector.width(side: iconSize, degrees: -Self.railRest * max(-1, min(1, d))) + 3
            }
            best = max(best, sum)
        }
        return best + padding * 2 + iconSize * 0.2
    }

    private func railMouseMoved(_ event: NSEvent) {
        guard let layout = settled else { return }
        let p = convert(event.locationInWindow, from: nil)
        // Rang aus den Ruhe-Positionen ableiten (stabil, springt nicht mit den wandernden Kacheln)
        let icons = iconIndices
        guard !icons.isEmpty else { return }
        let rest = icons.map { layout.frames[$0].midX + settledOffset.x }
        var focus: CGFloat
        if p.x <= rest[0] { focus = 0 } else if p.x >= rest[rest.count - 1] { focus = CGFloat(rest.count - 1) } else {
            var i = 0
            while i + 1 < rest.count && rest[i + 1] < p.x { i += 1 }
            let span = max(rest[i + 1] - rest[i], 1)
            focus = CGFloat(i) + (p.x - rest[i]) / span
        }
        if let old = railFocus, abs(old - focus) < 0.04 { return }
        setRailFocus(focus, mouseX: p.x)
    }

    private func setRailFocus(_ focus: CGFloat?, mouseX: CGFloat) {
        guard isRail, let layout = settled else { return }
        if focus == nil && railFocus == nil { return }
        railFocus = focus
        let placement = railPlacement(focus: focus, focusX: mouseX - settledOffset.x, width: layout.size.width)
        let k = focus.map { Int($0.rounded()) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            for (rank, idx) in iconIndices.enumerated() {
                guard let icon = entries[idx] as? IconView, let f = placement.frames[idx] else { continue }
                icon.animator().frame = f.offsetBy(dx: settledOffset.x, dy: settledOffset.y)
                icon.animator().turn = placement.turns[idx] ?? 0
                icon.animator().tilt = placement.leans[idx] ?? 0
                // Nähere Kacheln liegen vorn
                icon.layer?.zPosition = k.map { CGFloat(100 - abs(rank - $0)) } ?? CGFloat(rank)
            }
        }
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
    private var isArc: Bool { if case .arc = arrangement { return true } else { return false } }

    private func setHovered(_ icon: IconView?) {
        clearHoverTask?.cancel()
        guard isRadial || isArc, let layout = settled else { return }
        hovered = icon
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        // Den App-Namen zeigt der Tooltip – in der Mitte steht nichts mehr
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
                    let push: CGFloat = isArc ? iconSize * 0.28 : 7     // im Bogen hebt sich die Karte deutlicher
                    target = base.insetBy(dx: -grow, dy: -grow * (base.height / base.width))
                        .offsetBy(dx: dx / len * push, dy: dy / len * push)
                }
                view.animator().frame = target
            }
            handle.animator().alphaValue = hovered == nil ? layout.handleAlpha : 0
            namePill.animator().alphaValue = 0
        }
    }

    /// Einfügeposition im Kreis: Winkel der Maus um die Mitte → Platz zwischen den Symbolen
    func radialInsertion(at point: NSPoint) -> (index: Int, marker: NSPoint)? {
        guard isRadial, let layout = settled else { return nil }
        let icons = iconIndices
        let center = NSPoint(x: layout.center.x + settledOffset.x, y: layout.center.y + settledOffset.y)
        var angle = atan2(point.y - center.y, point.x - center.x) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        let count = max(icons.count, 1)
        let step = 2 * .pi / CGFloat(count)
        // Rang = Anzahl der Symbole, deren Winkel vor der Maus liegt (im Uhrzeigersinn ab oben)
        let rank = min(Int((angle / step).rounded(.up)), icons.count)
        let index = rank < icons.count ? icons[rank] : entries.count
        // Markierung genau zwischen den beiden Nachbarn
        let markerAngle = -CGFloat.pi / 2 + step * (CGFloat(rank) - 0.5)
        let r = radius(for: icons.count)
        let marker = NSPoint(x: center.x + cos(markerAngle) * r, y: center.y + sin(markerAngle) * r)
        return (index, marker)
    }

    private func radius(for count: Int) -> CGFloat {
        if radiusOverride > 0 { return radiusOverride }
        return max(iconSize * 0.95, CGFloat(max(count, 1)) * (iconSize + spacing + 4) / (2 * .pi))
    }

    private func entrySize(_ view: NSView, horizontal: Bool) -> NSSize {
        if view is SeparatorView {
            return horizontal ? NSSize(width: 9, height: iconSize) : NSSize(width: iconSize, height: 9)
        }
        return NSSize(width: iconSize, height: iconSize + IconView.dotSpace)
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
        let cellH = iconSize + IconView.dotSpace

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
            return FanLayout(size: size, frames: frames, rotations: rotations, alphas: alphas,
                             handleFrame: handleFrame, handleAlpha: 0)

        case .pile(let horizontal) where pileStyle == .loose:
            // Locker nebeneinander: wie hingeworfene Karten, die sich halb überdecken
            let icons = iconIndices
            let k = min(6, icons.count)
            let step = iconSize * 0.5
            let tilts: [CGFloat] = [-9, 7, -4, 11, -6, 5]
            let jitter: [CGFloat] = [0, 0.07, -0.04, 0.06, -0.05, 0.03]
            let spread = step * CGFloat(max(k - 1, 0))
            let m = iconSize * 0.14
            let width = padding * 2 + iconSize + (horizontal ? spread : 0) + m * 2
            let height = padding * 2 + cellH + (horizontal ? 0 : spread) + m * 2 + (title != nil ? titleHeight : 0)
            for i in entries.indices { alphas[i] = 0; frames[i] = NSRect(x: padding, y: padding, width: 1, height: 1) }
            let pileOrder = anchorEnd ? Array(icons.reversed()) : icons
            for (rank, idx) in pileOrder.enumerated() {
                let r = CGFloat(min(rank, max(k - 1, 0)))
                let j = jitter[rank % jitter.count] * iconSize
                frames[idx] = NSRect(x: padding + m + (horizontal ? step * r : j),
                                     y: padding + m + (horizontal ? j : step * r),
                                     width: iconSize, height: cellH)
                rotations[idx] = rank < k ? tilts[rank % tilts.count] : 0
                alphas[idx] = rank < k ? 1 : 0
            }
            return FanLayout(size: NSSize(width: width, height: height), frames: frames, rotations: rotations,
                             alphas: alphas, handleFrame: NSRect(x: padding, y: padding, width: iconSize, height: iconSize),
                             handleAlpha: 0)

        case .pile where pileStyle == .tower:
            // Hoher Turm: Kacheln übereinander, das oberste Symbol obenauf. Ab 7 Apps neigt er sich.
            let icons = iconIndices
            let k = min(8, icons.count)
            let rise = iconSize * 0.24
            let leaning = icons.count >= 7
            let lean: CGFloat = leaning ? 3.2 : 0                     // Grad pro Etage
            let drift: CGFloat = leaning ? iconSize * 0.07 : 0        // seitlicher Versatz pro Etage
            let wiggle: [CGFloat] = [-3, 2.5, -1.5, 3, -2, 1.5, -2.5, 2]
            let m = iconSize * 0.14
            let width = padding * 2 + iconSize + drift * CGFloat(max(k - 1, 0)) + m * 2
            let height = padding * 2 + cellH + rise * CGFloat(max(k - 1, 0)) + m * 2 + (title != nil ? titleHeight : 0)
            for i in entries.indices { alphas[i] = 0; frames[i] = NSRect(x: padding, y: padding, width: 1, height: 1) }
            let pileOrder = anchorEnd ? Array(icons.reversed()) : icons
            let bottomY = padding + m + rise * CGFloat(max(k - 1, 0))
            for (rank, idx) in pileOrder.enumerated() {
                let level = CGFloat(max(k - 1 - rank, 0))             // 0 = unten
                frames[idx] = NSRect(x: padding + m + drift * level, y: bottomY - rise * level,
                                     width: iconSize, height: cellH)
                rotations[idx] = rank < k ? lean * level + wiggle[rank % wiggle.count] : 0
                alphas[idx] = rank < k ? 1 : 0
            }
            return FanLayout(size: NSSize(width: width, height: height), frames: frames, rotations: rotations,
                             alphas: alphas, handleFrame: NSRect(x: padding, y: padding, width: iconSize, height: iconSize),
                             handleAlpha: 0)

        case .pile(let horizontal):
            let icons = iconIndices
            let k = min(4, icons.count)
            let offset = iconSize * 0.16
            let tilt: [CGFloat] = [-8, 6, -4, 9]
            let spread = offset * CGFloat(max(k - 1, 0))
            let width = padding * 2 + iconSize + (horizontal ? spread : 0) + iconSize * 0.12
            let height = padding * 2 + cellH + (horizontal ? 0 : spread) + iconSize * 0.08 + (title != nil ? titleHeight : 0)
            for (i, _) in entries.enumerated() { alphas[i] = 0 }
            let pileOrder = anchorEnd ? Array(icons.reversed()) : icons
            for (rank, idx) in pileOrder.enumerated() {
                let r = CGFloat(min(rank, max(k - 1, 0)))
                frames[idx] = NSRect(x: padding + iconSize * 0.06 + (horizontal ? offset * r : 0),
                                     y: padding + iconSize * 0.04 + (horizontal ? 0 : offset * r),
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
            let h = max(26, iconSize * 0.72)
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
            let radius = self.radius(for: count)
            let side = (radius + iconSize / 2 + IconView.dotSpace + padding) * 2
            let center = NSPoint(x: side / 2, y: side / 2)
            for i in entries.indices {
                let s = entrySize(entries[i], horizontal: true)
                frames[i] = NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
                alphas[i] = 0
            }
            for (rank, idx) in icons.enumerated() {
                // oben beginnen, im Uhrzeigersinn
                let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(rank) / CGFloat(count)
                let cx = center.x + cos(angle) * radius
                let cy = center.y + sin(angle) * radius
                frames[idx] = NSRect(x: cx - iconSize / 2, y: cy - cellH / 2, width: iconSize, height: cellH)
                alphas[idx] = 1
            }
            let h = max(22, iconSize * 0.5)
            return FanLayout(size: NSSize(width: side, height: side), frames: frames, rotations: rotations,
                             alphas: alphas, handleFrame: NSRect(x: center.x - h / 2, y: center.y - h / 2, width: h, height: h),
                             handleAlpha: 0.9, pivot: center)

        case .rail:
            let width = railWidth()
            let cellH = iconSize + IconView.dotSpace
            let size = NSSize(width: width, height: shelfY + railRodHeight + padding + IconView.dotSpace)
            let placement = railPlacement(focus: nil, focusX: 0, width: width)
            var turns = Array(repeating: CGFloat(0), count: n)
            for i in entries.indices {
                if let f = placement.frames[i] {
                    frames[i] = f
                    turns[i] = placement.turns[i] ?? 0
                } else {
                    frames[i] = NSRect(x: padding, y: railTop, width: 1, height: 1)
                    alphas[i] = 0
                }
            }
            var l = FanLayout(size: size, frames: frames, rotations: rotations, alphas: alphas,
                              handleFrame: NSRect(x: padding, y: padding, width: 1, height: 1), handleAlpha: 0)
            l.turns = turns
            return l

        case .arc(let direction):
            // Wie ein Blatt Spielkarten: die Symbole liegen auf einem Bogen um den Stapel,
            // jedes leicht in Bogenrichtung gekippt. Die Richtung zeigt weg vom Bildschirmrand.
            let icons = iconIndices
            let n = max(icons.count, 1)
            let gap = iconSize + spacing + 6
            let maxSpan = CGFloat.pi * 0.9
            let r = radiusOverride > 0 ? radiusOverride : max(iconSize * 1.7, CGFloat(n - 1) * gap / maxSpan)
            let step = n > 1 ? min(gap / r, maxSpan / CGFloat(n - 1)) : 0
            var rel: [NSPoint] = []
            var tilts: [CGFloat] = []
            for rank in 0..<icons.count {
                let deviation = (CGFloat(n - 1) / 2 - CGFloat(rank)) * step
                let theta = direction + deviation
                rel.append(NSPoint(x: cos(theta) * r, y: -sin(theta) * r))     // y nach unten
                tilts.append(-deviation * 180 / .pi * 0.45)
            }
            let margin = iconSize * 0.3 + 10    // Platz zum Anheben beim Drüberfahren
            let halfW = iconSize / 2 + margin, halfH = cellH / 2 + margin
            // Der Platz des Stapels gehört mit zum Fenster – sonst verlässt die Maus beim Auffächern das Dock
            let home = iconSize * 0.75
            let minX = min((rel.map(\.x).min() ?? 0) - halfW, -home), maxX = max((rel.map(\.x).max() ?? 0) + halfW, home)
            let minY = min((rel.map(\.y).min() ?? 0) - halfH, -home), maxY = max((rel.map(\.y).max() ?? 0) + halfH, home)
            let size = NSSize(width: maxX - minX, height: maxY - minY)
            let pivot = NSPoint(x: -minX, y: -minY)
            for i in entries.indices {
                frames[i] = NSRect(x: size.width / 2, y: size.height / 2, width: 1, height: 1)
                alphas[i] = 0
            }
            for (rank, idx) in icons.enumerated() {
                frames[idx] = NSRect(x: pivot.x + rel[rank].x - iconSize / 2, y: pivot.y + rel[rank].y - cellH / 2,
                                     width: iconSize, height: cellH)
                rotations[idx] = tilts[rank]
                alphas[idx] = 1
            }
            return FanLayout(size: size, frames: frames, rotations: rotations, alphas: alphas,
                             handleFrame: NSRect(x: size.width / 2, y: size.height / 2, width: 1, height: 1),
                             handleAlpha: 0, pivot: pivot)
        }
    }

    /// Wendet eine Anordnung an. `offset` verschiebt alles (für Animationen in einem größeren Fenster).
    /// Längste zusätzliche Verzögerung beim gestaffelten Aus-/Einrollen
    static let maxStagger: TimeInterval = 0.22

    func apply(_ arrangement: FanArrangement, offset: NSPoint = .zero, animated: Bool, duration: TimeInterval = 0.28) {
        let previous = self.arrangement
        self.arrangement = arrangement
        let l = layout(for: arrangement)
        settled = l
        settledOffset = offset
        hovered = nil
        namePill.alphaValue = 0
        railFocus = nil
        if arrangement != .rail {
            for view in entries { view.layer?.zPosition = 0 }
        } else {
            for (rank, idx) in iconIndices.enumerated() { entries[idx].layer?.zPosition = CGFloat(rank) }
        }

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
        let isSpread: (FanArrangement) -> Bool = {
            switch $0 { case .row, .arc, .rail: return true; default: return false }
        }
        if animated, isPile(previous) != isPile(arrangement), isSpread(isPile(arrangement) ? previous : arrangement) {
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
                    let alpha = l.alphas[i], tilt = l.rotations[i], delay = delays[i], turn = l.turns?[i] ?? 0
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        NSAnimationContext.runAnimationGroup({ ctx in
                            ctx.duration = duration
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.2, 1.0)
                            ctx.allowsImplicitAnimation = true
                            view.animator().frame = f
                            view.animator().alphaValue = alpha
                            (view as? IconView)?.animator().tilt = tilt
                            (view as? IconView)?.animator().turn = turn
                        }, completionHandler: nil)
                    }
                } else if animated {
                    view.animator().frame = f
                    view.animator().alphaValue = l.alphas[i]
                    (view as? IconView)?.animator().tilt = l.rotations[i]
                    (view as? IconView)?.animator().turn = l.turns?[i] ?? 0
                } else {
                    view.frame = f
                    view.alphaValue = l.alphas[i]
                    (view as? IconView)?.tilt = l.rotations[i]
                    (view as? IconView)?.turn = l.turns?[i] ?? 0
                }
            }
            // Stange über den Kacheln
            let rod = NSRect(x: offset.x + self.padding * 0.5, y: offset.y + self.shelfY,
                             width: max(l.size.width - self.padding, 1), height: self.railRodHeight)
            let rodAlpha: CGFloat = arrangement == .rail ? 1 : 0
            if animated {
                self.railRod.animator().frame = rod
                self.railRod.animator().alphaValue = rodAlpha
            } else {
                self.railRod.frame = rod
                self.railRod.alphaValue = rodAlpha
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

    /// Kurzes Schwanken des Stapels (vor allem beim hohen Turm) – gedämpft, etwa eine halbe Sekunde
    func wobble() {
        guard case .pile = arrangement, let layout = settled else { return }
        let amp: CGFloat = pileStyle == .tower ? 4.5 : (pileStyle == .loose ? 2 : 2.5)
        let swings: [CGFloat] = [1, -0.7, 0.4, -0.15, 0]
        Task { @MainActor [weak self] in
            for (n, f) in swings.enumerated() {
                guard let self, case .pile = self.arrangement else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.09
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    ctx.allowsImplicitAnimation = true
                    for (i, view) in self.entries.enumerated() {
                        guard let icon = view as? IconView, layout.alphas[i] > 0 else { continue }
                        // höhere Etagen schwanken stärker
                        let height = self.pileStyle == .tower ? max(0, (layout.size.height - layout.frames[i].maxY) / max(self.iconSize, 1)) + 0.4 : 1
                        icon.animator().tilt = layout.rotations[i] + amp * f * height * (n == 0 ? 0.8 : 1)
                    }
                }, completionHandler: nil)
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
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
