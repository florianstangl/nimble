import SwiftUI
import AppKit

/// Aktualisiert die Ansicht jede Sekunde, solange das Fenster offen ist
@MainActor
final class TrackerModel: ObservableObject {
    @Published var tick = 0
    /// Angeklickter Balken (nil = ganzer Zeitraum)
    @Published var selected: Int?
    var lastPeriod = ""
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick += 1 }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

struct TrackerView: View {
    @ObservedObject var store: DockStore
    @StateObject private var model = TrackerModel()
    @AppStorage("dost.trackerPeriod") private var periodRaw: String = InputPeriod.day.rawValue

    private let green = Color(red: 0.22, green: 0.80, blue: 0.45)
    private let blue = Color(red: 0.23, green: 0.60, blue: 1.0)
    private let yellow = Color(red: 0.95, green: 0.75, blue: 0.10)

    private var period: InputPeriod { InputPeriod(rawValue: periodRaw) ?? .day }

    var body: some View {
        let _ = model.tick   // sorgt für die Live-Aktualisierung
        let summary = InputTracker.shared.summary(for: period)
        let selectedBar: (label: String, value: InputDayStats)? = model.selected.flatMap {
            summary.bars.indices.contains($0) ? summary.bars[$0] : nil
        }
        let total = selectedBar?.value ?? summary.total

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Bewegungs-Statistik").font(.title2.bold())
                Spacer()
                Picker("", selection: $periodRaw) {
                    ForEach(InputPeriod.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .frame(width: 360)
            }

            HStack(spacing: 8) {
                if let bar = selectedBar {
                    Text("Ausgewählt: \(bar.label)")
                        .font(.headline)
                    Button("Zurück zum ganzen Zeitraum") { model.selected = nil }
                        .controlSize(.small)
                } else {
                    Text(period == .day ? "Heute" : "Ganzer Zeitraum: \(period.label)")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("· Tipp: auf einen Balken klicken, um seine Werte zu sehen")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !store.config.tracker.enabled {
                Text("Der Zähler ist ausgeschaltet. Einschalten unter Einstellungen → Bewegung.")
                    .foregroundStyle(.secondary)
            }

            // Kennzahlen
            HStack(spacing: 12) {
                card("Mausweg", FunMath.formatDistance(FunMath.meters(total)), FunMath.distanceComparison(FunMath.meters(total)), green)
                card("Linksklicks", "\(total.leftClicks)", "von \(total.clicks) Klicks insgesamt", blue)
                card("Rechtsklicks", "\(total.rightClicks)", "Kontextmenüs & Co.", blue)
                card("Mittelklicks", "\(total.otherClicks)", "Mausrad gedrückt", blue)
            }
            HStack(spacing: 12) {
                card("Scrollweg", FunMath.formatDistance(total.scrollMM / 1000), "\(FunMath.distanceComparison(total.scrollMM / 1000)) gescrollt", yellow)
                if store.config.tracker.countKeys {
                    card("Tasten", "\(total.keys)", "Tastenanschläge", green)
                }
                card("Kalorien", String(format: "%.3f kcal", FunMath.kcal(total)).replacingOccurrences(of: ".", with: ","),
                     "≈ \(Int(FunMath.sugarGrains(total).rounded())) Zuckerkörner", yellow)
                card("Lkw geschoben", FunMath.formatDistance(FunMath.truckMeters(total)),
                     "So weit hättest du mit derselben Kraft einen 7,5-Tonner geschoben", blue)
            }
            Text("Mausweg = Strecke, die der Mauszeiger auf dem Bildschirm zurücklegt (in echten Zentimetern deines Bildschirms).")
                .font(.caption2)
                .foregroundStyle(.secondary)

            // Diagramm
            VStack(alignment: .leading, spacing: 6) {
                Text("Mausweg im Verlauf").font(.headline)
                BarChart(bars: summary.bars.map { ($0.label, FunMath.meters($0.value)) }, color: green,
                         selected: model.selected) { index in
                    model.selected = (model.selected == index) ? nil : index
                }
                .frame(height: 160)
            }

            HStack {
                Text("Alle Werte bleiben auf deinem Mac. Gezählt wird nur die Anzahl – nie, was du tippst oder anklickst. Kalorien und Lkw sind Spaß-Schätzungen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: 820, minHeight: 600)
        .onAppear { model.start() }
        .onChange(of: periodRaw) { model.selected = nil }
        .onDisappear { model.stop() }
    }

    private func card(_ title: String, _ value: String, _ detail: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.caption.bold())
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
    }
}

/// Schlichtes Balkendiagramm ohne Zusatz-Bibliothek
struct BarChart: View {
    let bars: [(String, Double)]
    let color: Color
    var selected: Int? = nil
    var onSelect: (Int) -> Void = { _ in }

    var body: some View {
        let maxValue = max(bars.map { $0.1 }.max() ?? 0, 0.0001)
        GeometryReader { geo in
            let count = max(bars.count, 1)
            let spacing: CGFloat = count > 20 ? 2 : 6
            let barWidth = max(2, (geo.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    VStack(spacing: 3) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(color.opacity(selected == nil || selected == index ? (bar.1 > 0 ? 0.85 : 0.15) : 0.3))
                            .overlay(RoundedRectangle(cornerRadius: 3)
                                .stroke(Color.primary.opacity(selected == index ? 0.6 : 0), lineWidth: 1.5))
                            .frame(width: barWidth, height: max(2, (geo.size.height - 18) * CGFloat(bar.1 / maxValue)))
                            .help("\(bar.0): \(FunMath.formatDistance(bar.1))")
                        Text(count <= 12 || Int(bar.0).map({ $0 % 5 == 0 || $0 == 1 }) == true ? bar.0 : " ")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .frame(width: max(barWidth, 14))
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(index) }
                }
            }
        }
    }
}
