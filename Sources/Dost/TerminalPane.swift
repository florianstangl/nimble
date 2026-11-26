import AppKit

/// Einfaches Terminal in der Systemkonsole: Befehl eingeben, Enter, Ausgabe erscheint darüber.
/// Läuft über die zsh. Programme, die den ganzen Bildschirm brauchen (vim, top, ssh mit Passwort), gehen hier nicht –
/// dafür das echte Terminal benutzen.
@MainActor
final class TerminalPane: NSObject, NSTextFieldDelegate {
    let output: NSTextView
    let input = NSTextField()
    let promptLabel = NSTextField(labelWithString: "")
    let stopButton = NSButton()
    let openTerminalButton = NSButton()

    private var cwd = FileManager.default.homeDirectoryForCurrentUser
    private var history: [String] = []
    private var historyIndex = 0
    private var running: Process?
    private var pipe: Pipe?
    private var collectingPwd = false
    private var pwdBuffer = ""
    private let marker = "__ANDOCK_PWD__"
    private let color: NSColor
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)

    init(output: NSTextView, color: NSColor) {
        self.output = output
        self.color = color
        super.init()

        promptLabel.font = bold
        promptLabel.textColor = color
        promptLabel.translatesAutoresizingMaskIntoConstraints = false

        input.font = font
        input.textColor = color
        input.isBordered = false
        input.drawsBackground = true
        input.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        input.focusRingType = .none
        input.placeholderString = "z. B.  ls -la   ·   df -h   ·   ping -c 3 apple.com"
        input.delegate = self
        input.translatesAutoresizingMaskIntoConstraints = false
        input.wantsLayer = true
        input.layer?.cornerRadius = 5

        stopButton.title = "Stopp"
        stopButton.bezelStyle = .rounded
        stopButton.controlSize = .small
        stopButton.target = self
        stopButton.action = #selector(stopClicked(_:))
        stopButton.isEnabled = false
        stopButton.translatesAutoresizingMaskIntoConstraints = false

        openTerminalButton.title = "Im echten Terminal öffnen ↗"
        openTerminalButton.bezelStyle = .inline
        openTerminalButton.controlSize = .small
        openTerminalButton.target = self
        openTerminalButton.action = #selector(openRealTerminal(_:))
        openTerminalButton.toolTip = "Öffnet die Terminal-App im aktuellen Ordner"
        openTerminalButton.translatesAutoresizingMaskIntoConstraints = false

        updatePrompt()
        append("Dost-Terminal – Befehle laufen in der zsh. ↑/↓ blättert durch frühere Befehle, „clear“ leert die Ausgabe.\n", dim: true)
    }

    private func updatePrompt() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = cwd.path == home ? "~" : cwd.lastPathComponent
        promptLabel.stringValue = "\(path) %"
    }

    // MARK: Eingabe

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            submit()
            return true
        }
        if selector == #selector(NSResponder.moveUp(_:)) {
            guard !history.isEmpty else { return true }
            historyIndex = max(0, historyIndex - 1)
            input.stringValue = history[historyIndex]
            return true
        }
        if selector == #selector(NSResponder.moveDown(_:)) {
            guard !history.isEmpty else { return true }
            historyIndex = min(history.count, historyIndex + 1)
            input.stringValue = historyIndex < history.count ? history[historyIndex] : ""
            return true
        }
        return false
    }

    private func submit() {
        let command = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        input.stringValue = ""
        guard !command.isEmpty else { return }
        history.append(command)
        historyIndex = history.count
        append("\(promptLabel.stringValue) \(command)\n", boldLine: true)
        if command == "clear" {
            output.string = ""
            return
        }
        guard running == nil else {
            append("Es läuft noch ein Befehl – erst „Stopp“ drücken.\n", dim: true)
            return
        }
        run(command)
    }

    // MARK: Ausführen

    private func run(_ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Am Ende das aktuelle Verzeichnis ausgeben, damit „cd“ erhalten bleibt
        process.arguments = ["-c", command + "\nprintf '\\n\(marker)%s' \"$PWD\""]
        process.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["TERM"] = "dumb"
        env["CLICOLOR"] = "0"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.receive(text) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 80_000_000)   // letzte Ausgabe abwarten
                self?.finished()
            }
        }
        collectingPwd = false
        pwdBuffer = ""
        do {
            try process.run()
            running = process
            self.pipe = pipe
            stopButton.isEnabled = true
        } catch {
            append("Fehler: \(error.localizedDescription)\n", dim: true)
        }
    }

    private func receive(_ text: String) {
        if collectingPwd {
            pwdBuffer += text
            return
        }
        if let range = text.range(of: marker) {
            let before = String(text[..<range.lowerBound])
            if !before.isEmpty { append(before) }
            collectingPwd = true
            pwdBuffer = String(text[range.upperBound...])
        } else {
            append(text)
        }
    }

    private func finished() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        running = nil
        stopButton.isEnabled = false
        let path = pwdBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            cwd = URL(fileURLWithPath: path)
            updatePrompt()
        }
    }

    /// Öffnet die Terminal-App von macOS im gleichen Ordner
    @objc private func openRealTerminal(_ sender: Any?) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([cwd], withApplicationAt: terminal, configuration: config) { _, _ in }
    }

    @objc private func stopClicked(_ sender: Any?) {
        running?.interrupt()
        append("^C\n", dim: true)
    }

    func stopRunning() {
        running?.terminate()
    }

    // MARK: Ausgabe

    private func append(_ text: String, dim: Bool = false, boldLine: Bool = false) {
        guard let storage = output.textStorage else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: boldLine ? bold : font,
            .foregroundColor: dim ? NSColor(white: 0.55, alpha: 1) : color
        ]
        storage.append(NSAttributedString(string: text, attributes: attrs))
        if storage.length > 120_000 {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - 80_000))
        }
        output.scrollToEndOfDocument(nil)
    }
}
