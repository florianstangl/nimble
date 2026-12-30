import AppKit
import AVFoundation
import CoreImage

// MARK: - Mausweg einer Aufnahme

/// Mit Bearbeitungsfenster nimmt Nimble ohne Mauszeiger auf und schreibt den Weg der Maus mit: Position,
/// Zeigerform (Pfeil, Hand, Textcursor …) und Klicks. Erst der Export zeichnet den Zeiger ein – als Pfeil wie
/// aufgenommen, als farbiger Zeigepunkt mit Kreis bei jedem Klick (für Hilfevideos) oder gar nicht.
/// Liegt als Begleitdatei `<Vorlage>.zeiger` (JSON) neben der Vorlage im Arbeitsordner.
struct PointerTrack: Codable, Sendable {
    /// Zeigerform: Bild (PNG, doppelte Auflösung) und Hotspot in Punkten, oben links
    struct Cursor: Codable, Sendable {
        var png: Data
        var hotX: Double
        var hotY: Double
        var width: Double
        var height: Double
    }

    var version = 1
    /// Größe des aufgenommenen Bereichs in Punkten (Umrechnung Punkte → Pixel im Video)
    var captureWidth: Double
    var captureHeight: Double
    /// Positionen: Zeit (Sekunden in der Vorlage), Ort 0…1 im Bereich (oben links), Index der Zeigerform
    var t: [Double] = []
    var x: [Float] = []
    var y: [Float] = []
    var c: [Int] = []
    /// Klicks: Zeit und Ort wie oben
    var clickT: [Double] = []
    var clickX: [Float] = []
    var clickY: [Float] = []
    var cursors: [Cursor] = []

    static func sidecar(for video: URL) -> URL {
        video.deletingPathExtension().appendingPathExtension("zeiger")
    }

    static func load(for video: URL) -> PointerTrack? {
        guard let data = try? Data(contentsOf: sidecar(for: video)),
              let track = try? JSONDecoder().decode(PointerTrack.self, from: data), !track.t.isEmpty else { return nil }
        return track
    }

    func save(for video: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.sidecar(for: video), options: .atomic)
    }

    /// Letzte Position bis Zeit `s` (davor: die erste)
    func index(at s: Double) -> Int? {
        guard !t.isEmpty else { return nil }
        var lo = 0, hi = t.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if t[mid] <= s { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

/// So erscheint der Zeiger im fertigen Video
enum PointerStyle: String, CaseIterable, Identifiable, Sendable {
    case arrow, dot, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .arrow: return "Pfeil"
        case .dot: return "Zeigepunkt"
        case .none: return "Ohne"
        }
    }
}

// MARK: - Mitschreiben während der Aufnahme

/// Fragt 60-mal je Sekunde die Maus ab (nur Änderungen werden gespeichert), 15-mal die Zeigerform, und merkt
/// sich Klicks. Zeiten zunächst in Rechnerzeit – `finish` rechnet sie in Zeiten der Vorlage um (ohne Pausen).
@MainActor
final class PointerRecorder {
    private let rect: () -> CGRect
    private var timer: Timer?
    private var monitors: [Any] = []
    private var track: PointerTrack
    private var pauses: [(start: Double, end: Double)] = []
    private var pausedAt: Double?
    private var known: [Int: Int] = [:]       // Hash der Zeigerform → Index
    private var cursor = 0
    private var ticks = 0

    init(rect: @escaping () -> CGRect) {
        self.rect = rect
        let r = rect()
        track = PointerTrack(captureWidth: max(r.width, 1), captureHeight: max(r.height, 1))
    }

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func start() {
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let handler: (NSEvent) -> Void = { [weak self] event in
            let time = event.timestamp, point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.click(at: point, time: time) }
        }
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { handler($0); return $0 }) { monitors.append(l) }
        sample()
    }

    func pause() { if pausedAt == nil { pausedAt = Self.now } }

    func resume() {
        guard let p = pausedAt else { return }
        pauses.append((p, Self.now))
        pausedAt = nil
    }

    /// Abfragen beenden
    func stop() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        resume()
    }

    /// Mausweg in Zeiten der Vorlage. `sessionStart`: Rechnerzeit des ersten Bilds.
    func finish(sessionStart: Double) -> PointerTrack? {
        stop()
        var out = track
        out.t = []; out.x = []; out.y = []; out.c = []
        out.clickT = []; out.clickX = []; out.clickY = []
        for i in track.t.indices {
            // vor dem ersten Bild: als Startposition behalten
            let f = fileTime(track.t[i], start: sessionStart) ?? (track.t[i] < sessionStart ? 0 : nil)
            guard let f else { continue }
            if let last = out.t.last, f <= last {
                // gleiche Zeit (z. B. mehrere Positionen vor dem Start): die neuere gilt
                out.x[out.x.count - 1] = track.x[i]; out.y[out.y.count - 1] = track.y[i]; out.c[out.c.count - 1] = track.c[i]
                continue
            }
            out.t.append(f); out.x.append(track.x[i]); out.y.append(track.y[i]); out.c.append(track.c[i])
        }
        for i in track.clickT.indices {
            guard let f = fileTime(track.clickT[i], start: sessionStart) else { continue }
            out.clickT.append(f); out.clickX.append(track.clickX[i]); out.clickY.append(track.clickY[i])
        }
        return out.t.isEmpty ? nil : out
    }

    /// Rechnerzeit → Zeit in der Vorlage; nil vor dem Start und in Pausen
    private func fileTime(_ h: Double, start: Double) -> Double? {
        guard h >= start else { return nil }
        var off = 0.0
        for p in pauses {
            if h >= p.end { off += p.end - p.start } else if h >= p.start { return nil }
        }
        return h - start - off
    }

    private func normalized(_ p: CGPoint) -> (Float, Float) {
        let r = rect()
        guard r.width > 0, r.height > 0 else { return (-1, -1) }
        return (Float((p.x - r.minX) / r.width), Float((r.maxY - p.y) / r.height))
    }

    private func sample() {
        if ticks % 4 == 0 { readCursor() }
        ticks += 1
        let (nx, ny) = normalized(NSEvent.mouseLocation)
        let n = track.t.count
        if n > 0, track.c[n - 1] == cursor, abs(track.x[n - 1] - nx) < 0.00005, abs(track.y[n - 1] - ny) < 0.00005 { return }
        track.t.append(Self.now); track.x.append(nx); track.y.append(ny); track.c.append(cursor)
    }

    private func click(at point: CGPoint, time: Double) {
        let (nx, ny) = normalized(point)
        track.clickT.append(time); track.clickX.append(nx); track.clickY.append(ny)
    }

    /// Aktuelle Zeigerform von macOS (auch die anderer Apps); neue Formen als Bild speichern
    private func readCursor() {
        guard let current = NSCursor.currentSystem, let tiff = current.image.tiffRepresentation else { return }
        var hasher = Hasher()
        hasher.combine(tiff)
        hasher.combine(current.hotSpot.x)
        hasher.combine(current.hotSpot.y)
        let key = hasher.finalize()
        if let index = known[key] {
            cursor = index
            return
        }
        let size = current.image.size
        var proposed = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2)
        guard size.width > 0, let cg = current.image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        track.cursors.append(.init(png: png, hotX: current.hotSpot.x, hotY: current.hotSpot.y,
                                   width: size.width, height: size.height))
        known[key] = track.cursors.count - 1
        cursor = track.cursors.count - 1
    }
}

// MARK: - Einzeichnen (Vorschau und Export)

/// Alles, was zum Zeichnen eines Bilds nötig ist – unveränderlich, damit der Zeichner auf beliebigen Threads läuft
struct PointerScript: @unchecked Sendable {
    let style: PointerStyle
    let color: CGColor
    let timeline: EditTimeline
    let frozen: [ClosedRange<Double>]
    /// Mausweg – nil bei Aufnahmen mit Zeiger im Bild oder vom iPhone (dann nur Tipps)
    let track: PointerTrack?
    let cursorImages: [CIImage?]
    /// Von Hand gesetzte Fingertipps (Originalzeit)
    var taps: [EditState.Tap] = []
    /// Verdeckte Bereiche (Originalzeit)
    var covers: [Cover] = []
    /// Größe des Videos in Pixeln
    let size: CGSize

    /// Pixel je Punkt
    var scale: CGFloat { size.width / CGFloat(max(track?.captureWidth ?? 1, 1)) }
    /// Größe eines Fingertipps: etwa eine Fingerkuppe auf dem iPhone, mit dem Bild wachsend
    var tapRadius: CGFloat { Self.tapRadius(for: size) }
    static func tapRadius(for size: CGSize) -> CGFloat { max(16, min(size.width, size.height) * 0.055) }
    static let dotRadius: CGFloat = 11
    static let clickDuration = 0.5

    /// Zeigerbilder einmal aus den PNGs lesen
    static func images(for track: PointerTrack) -> [CIImage?] {
        track.cursors.map { CIImage(data: $0.png) }
    }

    func render(over base: CIImage, at outputTime: Double) -> CIImage {
        let s = timeline.source(outputTime)
        // Standbild: auch der Zeiger bleibt stehen. Fingertipps und verdeckte Bereiche laufen mit der Zeit weiter –
        // sonst wäre nie zu sehen, was man in einem Standbild gesetzt hat.
        let still = frozen.first { s >= $0.lowerBound && s < $0.upperBound }?.lowerBound
        let covered = drawCovers(over: base, at: s, still: still)
        return drawTaps(over: drawPointer(over: covered, at: still ?? s), at: s).cropped(to: base.extent)
    }

    /// Bereiche unkenntlich machen – zuerst, damit Zeiger und Fingertipps darüber liegen.
    /// In einem Standbild gilt zusätzlich die Lage bei dessen erstem Bild: Das Bild steht, ein nachgeführter Bereich
    /// würde sonst weiterwandern und freigeben, was er verdecken soll.
    private func drawCovers(over base: CIImage, at s: Double, still: Double?) -> CIImage {
        var result = base
        for cover in covers {
            for t in [s, still].compactMap({ $0 }) where cover.visible(at: t) {
                let n = cover.coveredRect(at: t)
                let area = CGRect(x: n.minX * size.width, y: (1 - n.maxY) * size.height,
                                  width: n.width * size.width, height: n.height * size.height)
                    .integral.intersection(base.extent)
                guard !area.isNull, area.width >= 1, area.height >= 1 else { continue }
                result = Self.hidden(result, in: area, look: cover.look, size: size).composited(over: result)
            }
        }
        return result
    }

    /// Kantenlänge der Blöcke, über die vor dem Weichzeichnen gemittelt wird: etwa zwei Textzeilen einer Bildschirmaufnahme
    static func blurBlock(for size: CGSize) -> CGFloat { max(12, min(size.width, size.height) * 0.03) }

    /// Nur weichzeichnen ließe sich bei Text teils zurückrechnen. Deshalb erst in groben Blöcken mitteln (die Einzelheiten
    /// sind dann wirklich weg), danach weichzeichnen – das sieht ruhig aus. Gerechnet wird nur mit dem Bereich selbst.
    private static func hidden(_ image: CIImage, in area: CGRect, look: Cover.Look, size: CGSize) -> CIImage {
        switch look {
        case .black:
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: area)
        case .blur:
            let block = blurBlock(for: size)
            // CIPixellate mittelt nicht, es greift je Block einzelne Punkte heraus – deshalb vorher weichzeichnen
            return image.cropped(to: area).clampedToExtent()
                .applyingGaussianBlur(sigma: Double(block) * 0.5)
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block, kCIInputCenterKey: CIVector(x: area.midX, y: area.midY)])
                .applyingGaussianBlur(sigma: Double(block) * 0.6)
                .cropped(to: area)
        }
    }

    /// Fingertipp: gefüllter Kreis, der kurz stehen bleibt und verblasst, dazu ein Ring, der sich ausbreitet
    private func drawTaps(over base: CIImage, at s: Double) -> CIImage {
        var result = base
        let r = tapRadius
        for tap in taps where tap.visible(at: s) {
            let age = max(0, s - tap.t)
            let q = CGFloat(age / EditState.Tap.duration)
            let c = pixel(tap.x, tap.y)
            let ring = PointerDrawing.ring(radius: r * (1 + 1.3 * q), width: max(2, r * 0.13 * (1 - q) + 2),
                                           color: color, alpha: 1 - q)
            result = ring.transformed(by: .init(translationX: c.x - ring.extent.width / 2, y: c.y - ring.extent.height / 2))
                .composited(over: result)
            let fill = age < 0.2 ? 0.6 : max(0, 0.6 * (1 - (age - 0.2) / 0.25))
            if fill > 0.01 {
                let disc = PointerDrawing.tap(radius: r * (age < 0.08 ? 0.85 + 0.15 * CGFloat(age / 0.08) : 1),
                                              border: max(3, r * 0.1), color: color, alpha: CGFloat(fill))
                result = disc.transformed(by: .init(translationX: c.x - disc.extent.width / 2, y: c.y - disc.extent.height / 2))
                    .composited(over: result)
            }
        }
        return result
    }

    private func drawPointer(over base: CIImage, at s: Double) -> CIImage {
        guard style != .none, let track, let i = track.index(at: s) else { return base }
        let p = pixel(track.x[i], track.y[i])
        var result = base
        switch style {
        case .arrow:
            let c = track.c[i]
            guard c >= 0, c < track.cursors.count, let image = cursorImages[c] else { return base }
            let cur = track.cursors[c]
            let k = scale * CGFloat(cur.width) / max(image.extent.width, 1)
            let placed = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
            let origin = CGPoint(x: p.x - CGFloat(cur.hotX) * scale, y: p.y - CGFloat(cur.height - cur.hotY) * scale)
            result = placed.transformed(by: .init(translationX: origin.x - placed.extent.minX, y: origin.y - placed.extent.minY))
                .composited(over: result)
        case .dot:
            let r = Self.dotRadius * scale
            for k in track.clickT.indices {
                let age = s - track.clickT[k]
                guard age >= 0, age < Self.clickDuration else { continue }
                let q = CGFloat(age / Self.clickDuration)
                let ring = PointerDrawing.ring(radius: r * (1.1 + 1.7 * q), width: max(1.5, (3.5 - 1.5 * q) * scale),
                                               color: color, alpha: 1 - q)
                let c = pixel(track.clickX[k], track.clickY[k])
                result = ring.transformed(by: .init(translationX: c.x - ring.extent.width / 2, y: c.y - ring.extent.height / 2))
                    .composited(over: result)
            }
            let dot = PointerDrawing.dot(radius: r, border: max(1.5, 2 * scale), color: color)
            result = dot.transformed(by: .init(translationX: p.x - dot.extent.width / 2, y: p.y - dot.extent.height / 2))
                .composited(over: result)
        case .none:
            break
        }
        return result
    }

    /// Ort 0…1 (oben links) → Pixel im Bild (unten links)
    private func pixel(_ x: Float, _ y: Float) -> CGPoint {
        CGPoint(x: CGFloat(x) * size.width, y: (1 - CGFloat(y)) * size.height)
    }
}

enum PointerDrawing {
    /// Farbiger Punkt mit schwarzem Rand
    static func dot(radius: CGFloat, border: CGFloat, color: CGColor) -> CIImage {
        drawn(size: (radius + border) * 2 + 4) { ctx, c in
            let rect = CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(color.copy(alpha: 1) ?? color)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(border)
            ctx.strokeEllipse(in: rect)
        }
    }

    /// Fingerkuppe: Farbe durchscheinend, weißer Rand mit dunklem Saum (auf hellem und dunklem Grund sichtbar)
    static func tap(radius: CGFloat, border: CGFloat, color: CGColor, alpha: CGFloat) -> CIImage {
        drawn(size: (radius + border) * 2 + 6) { ctx, c in
            let rect = CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(color.copy(alpha: alpha) ?? color)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.35 * alpha / 0.6))
            ctx.setLineWidth(border + 2)
            ctx.strokeEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: min(1, alpha / 0.6)))
            ctx.setLineWidth(border)
            ctx.strokeEllipse(in: rect)
        }
    }

    /// Kreis, der sich bei einem Klick ausbreitet: Farbe mit dünnem schwarzem Rand (auf hellem und dunklem Grund sichtbar)
    static func ring(radius: CGFloat, width: CGFloat, color: CGColor, alpha: CGFloat) -> CIImage {
        drawn(size: radius * 2 + width * 2 + 6) { ctx, c in
            let rect = CGRect(x: c - radius, y: c - radius, width: radius * 2, height: radius * 2)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6 * alpha))
            ctx.setLineWidth(width + 2)
            ctx.strokeEllipse(in: rect)
            ctx.setStrokeColor(color.copy(alpha: alpha) ?? color)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: rect)
        }
    }

    private static func drawn(size: CGFloat, _ draw: (CGContext, CGFloat) -> Void) -> CIImage {
        let side = Int(ceil(size))
        guard side > 0, let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        ctx.setAllowsAntialiasing(true)
        draw(ctx, CGFloat(side) / 2)
        guard let image = ctx.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image)
    }
}

/// Anweisung für den Zeichner: ganze Länge, eine Bildspur, dazu das Skript
final class PointerInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let script: PointerScript

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, script: PointerScript) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.script = script
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Zeichnet den Zeiger in jedes Bild – für die Vorschau (AVPlayer) und den Export (AVAssetReader) gleich
final class PointerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let format: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
    ]

    var sourcePixelBufferAttributes: [String: any Sendable]? { format }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { format }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let ins = request.videoCompositionInstruction as? PointerInstruction,
              let source = request.sourceFrame(byTrackID: ins.trackID),
              let out = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "Nimble", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bild fehlt"]))
            return
        }
        let base = CIImage(cvPixelBuffer: source)
        let image = ins.script.render(over: base, at: request.compositionTime.seconds)
        ci.render(image, to: out)
        request.finish(withComposedVideoFrame: out)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
