import AppKit

/// Werte eines Tages
struct InputDayStats: Codable {
    var leftClicks = 0
    var rightClicks = 0
    var otherClicks = 0
    var keys = 0
    var mouseMM: Double = 0       // Mausweg in Millimetern
    var scrollMM: Double = 0      // Scrollweg in Millimetern

    init() {}

    enum CodingKeys: String, CodingKey { case leftClicks, rightClicks, otherClicks, keys, mouseMM, scrollMM }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        leftClicks = try c.decodeIfPresent(Int.self, forKey: .leftClicks) ?? 0
        rightClicks = try c.decodeIfPresent(Int.self, forKey: .rightClicks) ?? 0
        otherClicks = try c.decodeIfPresent(Int.self, forKey: .otherClicks) ?? 0
        keys = try c.decodeIfPresent(Int.self, forKey: .keys) ?? 0
        mouseMM = try c.decodeIfPresent(Double.self, forKey: .mouseMM) ?? 0
        scrollMM = try c.decodeIfPresent(Double.self, forKey: .scrollMM) ?? 0
    }

    static func + (a: InputDayStats, b: InputDayStats) -> InputDayStats {
        var r = InputDayStats()
        r.leftClicks = a.leftClicks + b.leftClicks
        r.rightClicks = a.rightClicks + b.rightClicks
        r.otherClicks = a.otherClicks + b.otherClicks
        r.keys = a.keys + b.keys
        r.mouseMM = a.mouseMM + b.mouseMM
        r.scrollMM = a.scrollMM + b.scrollMM
        return r
    }

    var clicks: Int { leftClicks + rightClicks + otherClicks }
}

/// Auswertungszeitraum
enum InputPeriod: String, CaseIterable, Identifiable {
    case day, week, month, year, all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: return "Heute"
        case .week: return "Woche"
        case .month: return "Monat"
        case .year: return "Jahr"
        case .all: return "Gesamt"
        }
    }
}

/// Zählt Klicks, Scrollen, Mausweg und (optional) Tastenanschläge – nur die Anzahl, nie den Inhalt.
/// Gespeichert wird pro Tag in ~/Library/Application Support/Dost/bewegung.json
@MainActor
final class InputTracker {
    static let shared = InputTracker()

    typealias DayStats = InputDayStats
    typealias Period = InputPeriod

    /// "2026-11-25" → Werte dieses Tages
    private(set) var days: [String: DayStats] = [:]
    private var monitors: [Any] = []
    private var lastMouse: NSPoint?
    private var saveTimer: Timer?
    private var dirty = false
    private(set) var running = false
    private var countKeys = true

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var fileURL: URL { AppPaths.file("bewegung.json") }

    // MARK: Start / Stopp

    func configure(enabled: Bool, countKeys: Bool) {
        self.countKeys = countKeys
        if enabled { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        running = true
        load()
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
                                                  .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                                  .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents, handler: { event in
            MainActor.assumeIsolated { InputTracker.shared.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouseEvents, handler: { event in
            MainActor.assumeIsolated { InputTracker.shared.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
        let t = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { InputTracker.shared.saveIfNeeded() }
        }
        RunLoop.main.add(t, forMode: .common)
        saveTimer = t
    }

    private func stop() {
        guard running else { return }
        running = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        saveTimer?.invalidate()
        saveTimer = nil
        saveIfNeeded()
    }

    // MARK: Zählen

    private func handle(_ event: NSEvent) {
        let key = Self.dayFormatter.string(from: Date())
        var d = days[key] ?? DayStats()
        switch event.type {
        case .leftMouseDown: d.leftClicks += 1
        case .rightMouseDown: d.rightClicks += 1
        case .otherMouseDown: d.otherClicks += 1
        case .keyDown:
            guard countKeys, !event.isARepeat else { return }
            d.keys += 1
        case .scrollWheel:
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            let points = (abs(event.scrollingDeltaY) + abs(event.scrollingDeltaX)) * factor
            d.scrollMM += Double(points) * mmPerPoint(at: NSEvent.mouseLocation)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let p = NSEvent.mouseLocation
            if let last = lastMouse {
                let dist = hypot(p.x - last.x, p.y - last.y)
                // Sprünge (z. B. zwischen Bildschirmen) nicht mitzählen
                if dist < 400 { d.mouseMM += Double(dist) * mmPerPoint(at: p) }
            }
            lastMouse = p
        default:
            return
        }
        days[key] = d
        dirty = true
    }

    /// Wie viele Millimeter ein Bildschirmpunkt auf dem Bildschirm unter der Maus wirklich ist
    private var mmCache: [CGDirectDisplayID: Double] = [:]
    private func mmPerPoint(at p: NSPoint) -> Double {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0.25
        }
        let id = CGDirectDisplayID(number.uint32Value)
        if let cached = mmCache[id] { return cached }
        let size = CGDisplayScreenSize(id)          // Millimeter
        let value = size.width > 0 ? Double(size.width) / Double(screen.frame.width) : 0.25
        mmCache[id] = value
        return value
    }

    // MARK: Speichern

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([String: DayStats].self, from: data) else { return }
        days = saved
    }

    func saveIfNeeded() {
        guard dirty else { return }
        dirty = false
        if let data = try? JSONEncoder().encode(days) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func resetAll() {
        days = [:]
        dirty = true
        saveIfNeeded()
    }

    // MARK: Auswerten

    /// Summe über den Zeitraum und die Balken für das Diagramm
    func summary(for period: Period) -> (total: DayStats, bars: [(label: String, value: DayStats)]) {
        let cal = Calendar(identifier: .iso8601)
        let today = cal.startOfDay(for: Date())
        func stats(_ date: Date) -> DayStats { days[Self.dayFormatter.string(from: date)] ?? DayStats() }

        var bars: [(label: String, value: DayStats)] = []
        switch period {
        case .day:
            // die letzten 7 Tage zur Einordnung, heute zuletzt
            for offset in (0..<7).reversed() {
                guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
                bars.append((Self.weekdayLabel(d), stats(d)))
            }
            return (stats(today), bars)
        case .week:
            let start = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
            var total = DayStats()
            for i in 0..<7 {
                guard let d = cal.date(byAdding: .day, value: i, to: start) else { continue }
                let s = stats(d)
                total = total + s
                bars.append((Self.weekdayLabel(d), s))
            }
            return (total, bars)
        case .month:
            let interval = cal.dateInterval(of: .month, for: today)
            let start = interval?.start ?? today
            let count = cal.range(of: .day, in: .month, for: today)?.count ?? 30
            var total = DayStats()
            for i in 0..<count {
                guard let d = cal.date(byAdding: .day, value: i, to: start) else { continue }
                let s = stats(d)
                total = total + s
                bars.append(("\(i + 1)", s))
            }
            return (total, bars)
        case .year:
            let year = cal.component(.year, from: today)
            var months = Array(repeating: DayStats(), count: 12)
            for (key, s) in days {
                guard let d = Self.dayFormatter.date(from: key), cal.component(.year, from: d) == year else { continue }
                let m = cal.component(.month, from: d) - 1
                months[m] = months[m] + s
            }
            let names = ["Jan", "Feb", "Mär", "Apr", "Mai", "Jun", "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"]
            let total = months.reduce(DayStats(), +)
            bars = zip(names, months).map { (label: $0.0, value: $0.1) }
            return (total, bars)
        case .all:
            var years: [Int: DayStats] = [:]
            for (key, s) in days {
                guard let d = Self.dayFormatter.date(from: key) else { continue }
                let y = cal.component(.year, from: d)
                years[y] = (years[y] ?? DayStats()) + s
            }
            let total = years.values.reduce(DayStats(), +)
            bars = years.keys.sorted().map { (label: "\($0)", value: years[$0] ?? DayStats()) }
            return (total, bars)
        }
    }

    private static func weekdayLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EE d.M."
        return f.string(from: date)
    }
}

// MARK: - Spaß-Umrechnungen

enum FunMath {
    /// Grobe, ehrlich gemeinte Spaß-Schätzung des Energieaufwands in Joule (inkl. Muskelwirkungsgrad ~25 %):
    /// Maus schieben ≈ 1,5 J pro Meter, Scrollen ≈ 0,5 J pro Meter Scrollweg, Klick/Taste ≈ 0,1 J.
    static func joules(_ s: InputDayStats) -> Double {
        s.mouseMM / 1000 * 1.5 + s.scrollMM / 1000 * 0.5 + Double(s.clicks) * 0.1 + Double(s.keys) * 0.1
    }

    static func kcal(_ s: InputDayStats) -> Double { joules(s) / 4184 }

    /// Ein Zuckerkorn (≈ 0,6 mg) hat etwa 0,0024 kcal
    static func sugarGrains(_ s: InputDayStats) -> Double { kcal(s) / 0.0024 }

    /// So weit hättest du mit derselben Energie einen 7,5-Tonner geschoben (Rollwiderstand 1,5 % → ≈ 1100 N)
    static func truckMeters(_ s: InputDayStats) -> Double { joules(s) / 1103 }

    static func meters(_ s: InputDayStats) -> Double { s.mouseMM / 1000 }

    static func formatDistance(_ m: Double) -> String {
        if m >= 1000 { return String(format: "%.2f km", m / 1000).replacingOccurrences(of: ".", with: ",") }
        if m >= 1 { return String(format: "%.1f m", m).replacingOccurrences(of: ".", with: ",") }
        return "\(Int((m * 100).rounded())) cm"
    }

    /// Passender Vergleich für eine Strecke
    static func distanceComparison(_ m: Double) -> String {
        let comparisons: [(Double, String)] = [
            (384_400_000, "Mal zum Mond"),
            (40_075_000, "Mal um die Erde"),
            (42_195, "Marathons"),
            (8_849, "Mount Everests hoch"),
            (330, "Eiffeltürme hoch"),
            (105, "Fußballfelder"),
            (12, "Schulbusse lang"),
            (0.3, "Lineale")
        ]
        for (unit, name) in comparisons where m >= unit {
            let n = m / unit
            let text = n >= 10 ? "\(Int(n.rounded()))" : String(format: "%.1f", n).replacingOccurrences(of: ".", with: ",")
            return "\(text) \(name)"
        }
        return "noch kein Lineal"
    }
}
