import AppKit

/// „Hacker-Konsole“: zeigt live, was im Hintergrund wirklich passiert –
/// das System-Protokoll, die Prozesse mit der höchsten Last und offene Netzwerkverbindungen.
@MainActor
final class ConsoleWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var logView: NSTextView!
    private var processView: NSTextView!
    private var networkView: NSTextView!
    private var headerLabel: NSTextField!
    private var graphView: ConsoleGraphView!
    private var terminal: TerminalPane!

    private var logProcess: Process?
    private var pendingLines: [String] = []
    private var linesPerSecond = 0
    private var lineCounter = 0
    private var timers: [Timer] = []
    private var statsSubscription: UUID?
    private var paused = false
    private var lineBudget: Double = 0
    private var settings: StatsConfig { DockStore.shared.config.stats }
    private lazy var hostName: String = Host.current().localizedName ?? "Mac"

    private let green = NSColor(srgbRed: 0.22, green: 0.88, blue: 0.48, alpha: 1)
    private let blue = NSColor(srgbRed: 0.35, green: 0.70, blue: 1.0, alpha: 1)
    private let yellow = NSColor(srgbRed: 1.0, green: 0.83, blue: 0.23, alpha: 1)
    private let dim = NSColor(white: 0.45, alpha: 1)
    private let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private let monoBold = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        start()
    }

    // MARK: Aufbau

    private func build() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "Dost – Systemkonsole"
        win.titlebarAppearsTransparent = true
        win.appearance = NSAppearance(named: .darkAqua)
        // Gleiches Glas-Design wie Docks und Kacheln – etwas durchsichtig
        win.backgroundColor = .clear
        win.isOpaque = false
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.collectionBehavior = [.fullScreenPrimary]

        let root = NSView()
        win.contentView = root
        var style = DockStore.shared.config.globalStyle
        style.cornerRadius = 0
        style.border = false
        if style.background == .none || style.background == .solid { style.background = .dark }
        let glass = DockBackgroundFactory.make(style: style, size: NSSize(width: 1180, height: 740))
        glass.frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        glass.autoresizingMask = [.width, .height]
        root.addSubview(glass)
        let shade = NSView(frame: glass.frame)
        shade.autoresizingMask = [.width, .height]
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        root.addSubview(shade)

        headerLabel = NSTextField(labelWithString: "")
        headerLabel.font = monoBold
        headerLabel.textColor = green
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(headerLabel)

        graphView = ConsoleGraphView()
        graphView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(graphView)

        let (logScroll, log) = makeTextArea()
        let (procScroll, proc) = makeTextArea()
        let (netScroll, net) = makeTextArea()
        logView = log
        processView = proc
        networkView = net

        let logTitle = sectionTitle("SYSTEMPROTOKOLL · LIVE")
        let procTitle = sectionTitle("PROZESSE · CPU-LAST")
        let netTitle = sectionTitle("NETZWERKVERBINDUNGEN")
        for v in [logScroll, procScroll, netScroll, logTitle, procTitle, netTitle] as [NSView] { root.addSubview(v) }

        // Terminal unten: eigene Befehle eingeben
        let (termScroll, termOutput) = makeTextArea()
        let termTitle = sectionTitle("TERMINAL · BEFEHL EINGEBEN UND ENTER")
        let pane = TerminalPane(output: termOutput, color: green)
        terminal = pane
        for v in [termScroll, termTitle, pane.promptLabel, pane.input, pane.stopButton, pane.openTerminalButton] as [NSView] { root.addSubview(v) }

        let pause = NSButton(title: "Pause", target: self, action: #selector(togglePause(_:)))
        pause.bezelStyle = .rounded
        pause.controlSize = .small
        pause.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(pause)

        let side: CGFloat = 400
        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 34),
            headerLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: pause.leadingAnchor, constant: -12),
            pause.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            pause.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            graphView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 10),
            graphView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            graphView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            graphView.heightAnchor.constraint(equalToConstant: 70),

            logTitle.topAnchor.constraint(equalTo: graphView.bottomAnchor, constant: 12),
            logTitle.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            logScroll.topAnchor.constraint(equalTo: logTitle.bottomAnchor, constant: 4),
            logScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            logScroll.bottomAnchor.constraint(equalTo: termTitle.topAnchor, constant: -10),
            logScroll.trailingAnchor.constraint(equalTo: procScroll.leadingAnchor, constant: -12),

            procTitle.topAnchor.constraint(equalTo: graphView.bottomAnchor, constant: 12),
            procTitle.leadingAnchor.constraint(equalTo: procScroll.leadingAnchor),
            procScroll.topAnchor.constraint(equalTo: procTitle.bottomAnchor, constant: 4),
            procScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            procScroll.widthAnchor.constraint(equalToConstant: side),
            procScroll.heightAnchor.constraint(equalTo: netScroll.heightAnchor, multiplier: 1.3),

            netTitle.topAnchor.constraint(equalTo: procScroll.bottomAnchor, constant: 10),
            netTitle.leadingAnchor.constraint(equalTo: netScroll.leadingAnchor),
            netScroll.topAnchor.constraint(equalTo: netTitle.bottomAnchor, constant: 4),
            netScroll.leadingAnchor.constraint(equalTo: procScroll.leadingAnchor),
            netScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            netScroll.bottomAnchor.constraint(equalTo: termTitle.topAnchor, constant: -10),

            termTitle.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            pane.openTerminalButton.centerYAnchor.constraint(equalTo: termTitle.centerYAnchor),
            pane.openTerminalButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            termScroll.topAnchor.constraint(equalTo: termTitle.bottomAnchor, constant: 4),
            termScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            termScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            termScroll.heightAnchor.constraint(equalToConstant: 170),
            pane.promptLabel.topAnchor.constraint(equalTo: termScroll.bottomAnchor, constant: 8),
            pane.promptLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            pane.input.centerYAnchor.constraint(equalTo: pane.promptLabel.centerYAnchor),
            pane.input.leadingAnchor.constraint(equalTo: pane.promptLabel.trailingAnchor, constant: 6),
            pane.input.trailingAnchor.constraint(equalTo: pane.stopButton.leadingAnchor, constant: -8),
            pane.stopButton.centerYAnchor.constraint(equalTo: pane.promptLabel.centerYAnchor),
            pane.stopButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            pane.promptLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
        pane.promptLabel.setContentHuggingPriority(.required, for: .horizontal)
        window = win
    }

    private func makeTextArea() -> (NSScrollView, NSTextView) {
        let scroll = NSTextView.scrollableTextView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.black.withAlphaComponent(0.28)
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = green.withAlphaComponent(0.25).cgColor
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.font = mono
        text.textColor = green
        text.textContainerInset = NSSize(width: 6, height: 6)
        return (scroll, text)
    }

    private func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
        label.textColor = dim
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    // MARK: Start / Stopp

    private func start() {
        guard timers.isEmpty else { return }
        startLogStream()

        let flush = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushLog() }
        }
        let header = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHeader() }
        }
        let procs = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshProcesses() }
        }
        let net = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNetwork() }
        }
        for t in [flush, header, procs, net] {
            RunLoop.main.add(t, forMode: .common)
            timers.append(t)
        }
        statsSubscription = SystemStats.shared.subscribe { [weak self] _ in self?.graphView.needsDisplay = true }
        graphView.startAnimating()
        updateHeader()
        refreshProcesses()
        refreshNetwork()
    }

    private func stop() {
        terminal?.stopRunning()
        timers.forEach { $0.invalidate() }
        timers.removeAll()
        logProcess?.terminate()
        logProcess = nil
        graphView?.stopAnimating()
        if let statsSubscription { SystemStats.shared.unsubscribe(statsSubscription) }
        statsSubscription = nil
    }

    func windowWillClose(_ notification: Notification) {
        stop()
    }

    @objc private func togglePause(_ sender: NSButton) {
        paused.toggle()
        sender.title = paused ? "Weiter" : "Pause"
    }

    // MARK: Systemprotokoll

    private func startLogStream() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--style", "compact", "--level", "info"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let buffer = LineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            let combined = buffer.leftover + chunk
            var lines = combined.components(separatedBy: "\n")
            buffer.leftover = lines.removeLast()
            let ready = lines
            Task { @MainActor in self?.enqueue(ready) }
        }
        do {
            try process.run()
            logProcess = process
        } catch {
            enqueue(["[Dost] Systemprotokoll konnte nicht gestartet werden: \(error.localizedDescription)"])
        }
    }

    private func enqueue(_ lines: [String]) {
        lineCounter += lines.count
        guard !paused else { return }
        pendingLines.append(contentsOf: lines.filter { !$0.isEmpty && !$0.hasPrefix("Filtering the log data") })
        // Nicht alles muss sichtbar sein: nur die neuesten Zeilen warten, der Rest wird übersprungen
        let keep = max(10, Int(settings.consoleSpeed * 2))
        if pendingLines.count > keep { pendingLines.removeFirst(pendingLines.count - keep) }
    }

    private func flushLog() {
        guard !pendingLines.isEmpty, let storage = logView.textStorage else { return }
        // Fenster verdeckt oder im Dock → nichts zeichnen
        guard let window, window.occlusionState.contains(.visible) else { return }
        // Tempo aus den Einstellungen (Zeilen pro Sekunde)
        lineBudget += settings.consoleSpeed * 0.1
        let take = min(Int(lineBudget), pendingLines.count)
        guard take > 0 else { return }
        lineBudget -= Double(take)
        let batch = Array(pendingLines.prefix(take))
        pendingLines.removeFirst(batch.count)

        let out = NSMutableAttributedString()
        for line in batch { out.append(colorize(line)) }
        storage.beginEditing()
        storage.append(out)
        if storage.length > 80_000 {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - 50_000))
        }
        storage.endEditing()
        logView.scrollToEndOfDocument(nil)
    }

    /// Kompaktes Format: "2026-11-25 10:00:01.123 Df prozess[123:abc] (subsystem) Nachricht"
    private func colorize(_ line: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4 else {
            return NSAttributedString(string: line + "\n", attributes: [.font: mono, .foregroundColor: dim])
        }
        let time = String(parts[1].prefix(12))
        let type = String(parts[2])
        let rest = String(parts[3])
        let colorful = settings.consoleColorful
        let color: NSColor
        switch type.first {
        case "E" where colorful: color = .systemRed
        case "F" where colorful: color = .systemPink
        case "I" where colorful: color = blue
        default: color = green
        }
        result.append(NSAttributedString(string: time + " ", attributes: [.font: mono, .foregroundColor: dim]))
        if let space = rest.firstIndex(of: " ") {
            let proc = String(rest[..<space])
            let msg = String(rest[space...])
            let name = proc.components(separatedBy: "[").first ?? proc
            result.append(NSAttributedString(string: name, attributes: [.font: monoBold, .foregroundColor: colorful ? yellow : green]))
            result.append(NSAttributedString(string: msg + "\n", attributes: [.font: mono, .foregroundColor: color]))
        } else {
            result.append(NSAttributedString(string: rest + "\n", attributes: [.font: mono, .foregroundColor: color]))
        }
        return result
    }

    // MARK: Kopfzeile

    private func updateHeader() {
        linesPerSecond = lineCounter
        lineCounter = 0
        let s = SystemStats.shared.current
        let uptime = Int(ProcessInfo.processInfo.systemUptime)
        let d = uptime / 86400, h = (uptime % 86400) / 3600, m = (uptime % 3600) / 60
        let host = hostName
        let blink = Int(Date().timeIntervalSince1970) % 2 == 0 ? "█" : " "
        headerLabel.stringValue = "> \(host.uppercased())  //  LÄUFT SEIT \(d)T \(h)H \(m)M  //  CPU \(SystemStats.percent(s.cpu))  //  RAM \(SystemStats.percent(s.ram))  //  \(linesPerSecond) EREIGNISSE/S \(blink)"
    }

    // MARK: Prozesse und Netzwerk (im Hintergrund abgefragt)

    private func refreshProcesses() {
        guard !paused else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let raw = ConsoleWindowController.run("/bin/ps", ["-Aceo", "pid=,pcpu=,pmem=,comm=", "-r"])
            Task { @MainActor in self?.showProcesses(raw) }
        }
    }

    private func showProcesses(_ raw: String) {
        let out = NSMutableAttributedString()
        out.append(NSAttributedString(string: "  PID    CPU%   MEM%  PROZESS\n",
                                      attributes: [.font: monoBold, .foregroundColor: dim]))
        for line in raw.split(separator: "\n").prefix(40) {
            let cols = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard cols.count == 4 else { continue }
            let cpu = Double(cols[1].replacingOccurrences(of: ",", with: ".")) ?? 0
            let color: NSColor = !settings.consoleColorful ? green : (cpu > 50 ? .systemRed : (cpu > 10 ? yellow : green))
            func pad(_ v: Substring) -> String { String(repeating: " ", count: max(0, 6 - v.count)) + v }
            let row = "\(pad(cols[0])) \(pad(cols[1])) \(pad(cols[2]))  "
            out.append(NSAttributedString(string: row, attributes: [.font: mono, .foregroundColor: dim]))
            out.append(NSAttributedString(string: String(cols[3]) + "\n", attributes: [.font: mono, .foregroundColor: color]))
        }
        processView.textStorage?.setAttributedString(out)
    }

    private func refreshNetwork() {
        guard !paused else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let raw = ConsoleWindowController.run("/usr/sbin/lsof", ["-i", "-n", "-P"])
            Task { @MainActor in self?.showNetwork(raw) }
        }
    }

    private func showNetwork(_ raw: String) {
        let out = NSMutableAttributedString()
        var seen = Set<String>()
        var count = 0
        for line in raw.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard cols.count >= 9 else { continue }
            let name = String(cols[0]).replacingOccurrences(of: "\\x20", with: " ")
            let proto = String(cols[7])
            let address = String(cols[8])
            let state = cols.count > 9 ? String(cols[9]) : ""
            guard address.contains("->") else { continue }
            let key = name + address
            guard seen.insert(key).inserted else { continue }
            let remote = address.components(separatedBy: "->").last ?? address
            out.append(NSAttributedString(string: String(name.prefix(16)).padding(toLength: 17, withPad: " ", startingAt: 0),
                                          attributes: [.font: monoBold, .foregroundColor: settings.consoleColorful ? yellow : green]))
            out.append(NSAttributedString(string: "\(proto) → \(remote) \(state)\n",
                                          attributes: [.font: mono, .foregroundColor: (state.contains("ESTABLISHED") || !settings.consoleColorful) ? green : blue]))
            count += 1
            if count >= 60 { break }
        }
        if count == 0 {
            out.append(NSAttributedString(string: "keine aktiven Verbindungen sichtbar\n", attributes: [.font: mono, .foregroundColor: dim]))
        }
        networkView.textStorage?.setAttributedString(out)
    }

    nonisolated static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - Laufende Graphen oben in der Konsole

final class ConsoleGraphView: NSView {
    private var timer: Timer?
    private var phase: CGFloat = 0

    override var isFlipped: Bool { true }

    func startAnimating() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 10.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.occlusionState.contains(.visible) else { return }
                self.phase += 0.1
                self.needsDisplay = true
            }
        }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let stats = SystemStats.shared
        let series: [(String, [Double], NSColor)] = [
            ("CPU", stats.cpuHistory, NSColor(srgbRed: 0.22, green: 0.88, blue: 0.48, alpha: 1)),
            ("GPU", stats.gpuHistory, NSColor(srgbRed: 0.35, green: 0.70, blue: 1.0, alpha: 1)),
            ("RAM", stats.ramHistory, NSColor(srgbRed: 1.0, green: 0.83, blue: 0.23, alpha: 1))
        ]
        let gap: CGFloat = 12
        let w = (bounds.width - gap * 2) / 3
        for (i, s) in series.enumerated() {
            let rect = NSRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: bounds.height)
            NSColor.black.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            s.2.withAlphaComponent(0.25).setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            border.lineWidth = 1
            border.stroke()

            // Raster, das langsam durchläuft
            NSColor.white.withAlphaComponent(0.04).setStroke()
            let grid = NSBezierPath()
            let spacing: CGFloat = 14
            var x = rect.minX + (phase * 10).truncatingRemainder(dividingBy: spacing)
            while x < rect.maxX {
                grid.move(to: NSPoint(x: x, y: rect.minY + 2))
                grid.line(to: NSPoint(x: x, y: rect.maxY - 2))
                x += spacing
            }
            grid.stroke()

            let values = s.1
            if values.count > 1 {
                let inner = rect.insetBy(dx: 6, dy: 8)
                let step = inner.width / CGFloat(max(stats.historyLength - 1, 1))
                let startX = inner.maxX - step * CGFloat(values.count - 1)
                let path = NSBezierPath()
                for (j, v) in values.enumerated() {
                    let p = NSPoint(x: startX + CGFloat(j) * step, y: inner.maxY - inner.height * CGFloat(min(max(v, 0), 1)))
                    if j == 0 { path.move(to: p) } else { path.line(to: p) }
                }
                path.lineWidth = 1.5
                s.2.setStroke()
                path.stroke()
            }
            let current = Int(((s.1.last ?? 0) * 100).rounded())
            NSAttributedString(string: "\(s.0)  \(current)%", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: s.2
            ]).draw(at: NSPoint(x: rect.minX + 8, y: rect.minY + 5))
        }
    }
}

/// Rest einer angefangenen Zeile zwischen zwei Datenblöcken aus dem Protokoll
private final class LineBuffer: @unchecked Sendable {
    var leftover = ""
}
