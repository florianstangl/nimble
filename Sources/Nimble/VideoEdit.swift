import Foundation

// MARK: - Schnitt-Rechnung (ohne Oberfläche, für Editor und Export)

/// Bearbeitungsstand einer Aufnahme. Alle Zeiten in Sekunden der Originaldatei.
/// - `removed`: Stellen, die ganz herausfallen (Bild und Ton) – das Ergebnis wird kürzer.
/// - `cuts`: Schnitte je Spur (Bild = `EditState.video`, Tonquellen ab 0). Sie teilen eine Spur in Teile.
/// - `muted`: Stellen, an denen eine Tonspur still ist – das Bild läuft dort weiter.
/// - `frozen`: Stellen, an denen das Bild stehen bleibt (erstes Bild der Stelle) – der Ton läuft weiter.
/// - `levels`: Lautstärke und Ein-/Ausblenden je Teil einer Tonspur (zusätzlich zur Lautstärke der ganzen Quelle).
struct EditState: Equatable, Sendable {
    static let video = -1
    var removed: [ClosedRange<Double>] = []
    var cuts: [Int: [Double]] = [:]
    var muted: [Int: [ClosedRange<Double>]] = [:]
    var frozen: [ClosedRange<Double>] = []
    var levels: [Int: [AudioLevel]] = [:]
    /// Fingertipps, von Hand gesetzt (iPhone-Aufnahmen kennen keine Berührungen) – Originalzeit, sortiert
    var taps: [Tap] = []

    /// Ein Tipp: Zeit in der Aufnahme, Ort 0…1 im Bild (oben links)
    struct Tap: Equatable, Sendable {
        var t: Double
        var x: Float
        var y: Float
        /// So lange ist ein Tipp zu sehen (Sekunden)
        static let duration = 0.7
        /// Ist der Tipp zur Originalzeit `s` zu sehen?
        func visible(at s: Double) -> Bool { s >= t - 0.001 && s < t + Self.duration }
    }

    mutating func addTap(_ tap: Tap) {
        taps.append(tap)
        taps.sort { $0.t < $1.t }
    }

    /// Ändert sich das Ergebnis? (Schnitte allein ändern nichts.)
    var changesResult: Bool {
        !removed.isEmpty || !frozen.isEmpty || !taps.isEmpty || muted.values.contains { !$0.isEmpty }
            || levels.values.contains { $0.contains { !$0.isNeutral } }
    }

    /// Lautstärke des Teils `seg` einer Tonspur (gilt die Einstellung, in der die Mitte des Teils liegt)
    func level(lane: Int, segment seg: ClosedRange<Double>) -> AudioLevel {
        let mid = (seg.lowerBound + seg.upperBound) / 2
        return levels[lane]?.first { $0.range.contains(mid) } ?? AudioLevel(range: seg)
    }

    /// Lautstärke für genau den Teil `seg` setzen; andere Einstellungen werden dort abgeschnitten
    mutating func setLevel(_ level: AudioLevel, lane: Int) {
        var list: [AudioLevel] = []
        for old in levels[lane] ?? [] {
            for part in EditMath.subtract(old.range, minus: [level.range]) {
                var piece = old
                if part.lowerBound > old.range.lowerBound + EditMath.epsilon { piece.fadeIn = 0 }
                if part.upperBound < old.range.upperBound - EditMath.epsilon { piece.fadeOut = 0 }
                piece.range = part
                if !piece.isNeutral { list.append(piece) }
            }
        }
        if !level.isNeutral { list.append(level) }
        levels[lane] = list.isEmpty ? nil : list.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Schnitt bei `s`: eine Einstellung dort in zwei teilen – das Einblenden bleibt vorn, das Ausblenden hinten
    mutating func splitLevels(lane: Int, at s: Double) {
        guard var list = levels[lane], let i = list.firstIndex(where: {
            s > $0.range.lowerBound + EditMath.epsilon && s < $0.range.upperBound - EditMath.epsilon
        }) else { return }
        let old = list[i]
        var left = old, right = old
        left.range = old.range.lowerBound...s
        left.fadeOut = 0
        right.range = s...old.range.upperBound
        right.fadeIn = 0
        list.replaceSubrange(i...i, with: [left, right].filter { !$0.isNeutral })
        levels[lane] = list.isEmpty ? nil : list
    }
}

/// Lautstärke eines Ton-Teils: Faktor (1 = unverändert, bis `AudioGain.maximum`) und weiches Ein-/Ausblenden (Sekunden)
struct AudioLevel: Equatable, Sendable {
    var range: ClosedRange<Double>
    var gain: Float = 1
    var fadeIn: Double = 0
    var fadeOut: Double = 0

    var isNeutral: Bool { abs(gain - 1) < 0.001 && fadeIn <= 0.001 && fadeOut <= 0.001 }

    /// Ein- und Ausblenden passen zusammen in die Länge `length` (falls nötig anteilig gekürzt)
    func fades(length: Double) -> (fadeIn: Double, fadeOut: Double) {
        let total = fadeIn + fadeOut
        guard total > length, total > 0 else { return (fadeIn, fadeOut) }
        return (fadeIn * length / total, fadeOut * length / total)
    }

    /// Faktor an Stelle `t` (Sekunden ab Anfang des Teils), Teil `length` lang
    func factor(at t: Double, length: Double) -> Float {
        let (fi, fo) = fades(length: length)
        var f = gain
        if fi > 0.001, t < fi { f *= Float(max(0, t / fi)) }
        if fo > 0.001, t > length - fo { f *= Float(max(0, (length - t) / fo)) }
        return f
    }
}

enum EditMath {
    /// Kürzer als das gilt als „dieselbe Stelle“ (Sekunden)
    static let epsilon = 0.01

    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<Double>] = []
        for r in sorted {
            if let last = out.last, r.lowerBound <= last.upperBound + epsilon {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Stücke, die bleiben (Originalzeit)
    static func kept(duration: Double, removed: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        subtract(0...max(duration, 0), minus: removed)
    }

    /// `range` ohne die Löcher – was übrig bleibt, der Reihe nach
    static func subtract(_ range: ClosedRange<Double>, minus holes: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var start = range.lowerBound
        for h in merge(holes) where h.upperBound > start && h.lowerBound < range.upperBound {
            if h.lowerBound - start > epsilon { out.append(start...h.lowerBound) }
            start = max(start, h.upperBound)
        }
        if range.upperBound - start > epsilon { out.append(start...range.upperBound) }
        return out
    }

    /// Liegt `range` ganz in den Bereichen?
    static func covers(_ ranges: [ClosedRange<Double>], _ range: ClosedRange<Double>) -> Bool {
        subtract(range, minus: ranges).isEmpty
    }
}

/// Das Ergebnis als Zeitleiste: die behaltenen Stücke hintereinander.
/// Rechnet zwischen Originalzeit und Zeit im Ergebnis um und teilt Spuren an ihren Schnitten in Teile.
struct EditTimeline: Sendable {
    let duration: Double
    let state: EditState
    /// Behaltene Stücke (Originalzeit)
    let pieces: [ClosedRange<Double>]
    /// Wo jedes Stück im Ergebnis beginnt
    let starts: [Double]
    /// Länge des Ergebnisses
    let length: Double

    init(duration: Double, state: EditState) {
        self.duration = duration
        self.state = state
        pieces = EditMath.kept(duration: duration, removed: state.removed)
        var at = 0.0
        var starts: [Double] = []
        for p in pieces {
            starts.append(at)
            at += p.upperBound - p.lowerBound
        }
        self.starts = starts
        length = at
    }

    /// Originalzeit → Ergebniszeit (eine herausgenommene Stelle landet an der Naht dahinter)
    func output(_ s: Double) -> Double {
        for (i, p) in pieces.enumerated() {
            if s < p.lowerBound { return starts[i] }
            if s <= p.upperBound { return starts[i] + s - p.lowerBound }
        }
        return length
    }

    /// Ergebniszeit → Originalzeit; genau an einer Naht zählt das Stück dahinter
    func source(_ o: Double) -> Double {
        guard let last = pieces.last else { return 0 }
        for (i, p) in pieces.enumerated() {
            let end = starts[i] + p.upperBound - p.lowerBound
            if o < end - 1e-9 { return p.lowerBound + max(0, o - starts[i]) }
        }
        return last.upperBound
    }

    /// Teile einer Spur (Originalzeit): die behaltenen Stücke, an den Schnitten dieser Spur geteilt
    func segments(lane: Int) -> [ClosedRange<Double>] {
        let cuts = (state.cuts[lane] ?? []).sorted()
        var out: [ClosedRange<Double>] = []
        for p in pieces {
            var start = p.lowerBound
            for c in cuts where c > start + EditMath.epsilon && c < p.upperBound - EditMath.epsilon {
                out.append(start...c)
                start = c
            }
            out.append(start...p.upperBound)
        }
        return out
    }

    /// Der Teil einer Spur an Originalzeit `s` (am Ende des letzten Teils: dieser)
    func segment(lane: Int, at s: Double) -> ClosedRange<Double>? {
        let segs = segments(lane: lane)
        return segs.first { s >= $0.lowerBound && s < $0.upperBound } ?? segs.last { abs(s - $0.upperBound) < EditMath.epsilon }
    }

    /// Alle Nähte im Ergebnis (Schnitte aller Spuren, Anfang, Ende) – für Sprünge mit ↑ und ↓
    func boundaries(lanes: [Int]) -> [Double] {
        var all: [Double] = [0, length]
        for lane in lanes {
            for seg in segments(lane: lane) { all.append(output(seg.lowerBound)) }
        }
        var out: [Double] = []
        for t in all.sorted() where out.last.map({ t - $0 > EditMath.epsilon }) ?? true { out.append(t) }
        return out
    }

    /// Lautstärke einer Tonspur im Ergebnis: je Teil Anfang/Ende (Ergebniszeit) und Einstellung
    func levelSpans(lane: Int) -> [AudioGain.Span] {
        segments(lane: lane).map { seg in
            let l = state.level(lane: lane, segment: seg)
            let a = output(seg.lowerBound), b = output(seg.upperBound)
            let (fi, fo) = l.fades(length: b - a)
            return AudioGain.Span(start: a, end: b, gain: l.gain, fadeIn: fi, fadeOut: fo)
        }
    }

    /// Wo eine Tonspur im Ergebnis klingt: Originalstück und Ergebniszeit, an der es beginnt
    func audible(lane: Int) -> [(source: ClosedRange<Double>, at: Double)] {
        let muted = state.muted[lane] ?? []
        var out: [(source: ClosedRange<Double>, at: Double)] = []
        for (i, p) in pieces.enumerated() {
            for r in EditMath.subtract(p, minus: muted) {
                out.append((r, starts[i] + r.lowerBound - p.lowerBound))
            }
        }
        return out
    }
}
