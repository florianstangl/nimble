import AppKit
import Carbon

/// Wege, auf denen Text in eine App kommt. Kommt auf einem nichts an, nimmt das Makro den nächsten.
enum MacroRoute: CaseIterable {
    /// wie echte Tastendrücke
    case system
    /// Tastendrücke gezielt an die vordere App
    case app
    /// über die Bedienungshilfen direkt ins Feld
    case direct
}

/// Alles, was ein Makro außerhalb von Nimble anfasst. Prüfprogramme setzen hier eigene Funktionen ein.
@MainActor
struct MacroIO {
    var clipboard: () -> String = { NSPasteboard.general.string(forType: .string) ?? "" }
    var clipboardCount: () -> Int = { NSPasteboard.general.changeCount }
    var trusted: () -> Bool = { AXIsProcessTrusted() }
    /// Tastendrücke systemweit senden ist in macOS eine eigene Freigabe. Sie kann fehlen, obwohl „Bedienungshilfen“
    /// erteilt ist – dann verwirft macOS die Tasten ohne Fehler, gezielt an eine App kommen sie trotzdem an.
    var canPost: () -> Bool = { CGPreflightPostEventAccess() }
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var isRunning: (String) -> Bool = { id in
        NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.isFinishedLaunching && !$0.isTerminated }
    }
    var openLink: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var openApp: (String) -> Bool = { id in
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        return true
    }
    /// Cursor ins Eingabefeld der vorderen App setzen
    var focusField: () async -> Bool = {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return await FieldFinder.focus(pid: pid)
    }
    var fieldFocused: () async -> Bool = {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return await FieldFinder.stillFocused(pid: pid)
    }
    var fieldState: () async -> String? = {
        guard let pid = MacroIO.frontPID else { return nil }
        return await FieldFinder.state(pid: pid)
    }
    /// Läuft die App schon, kann sie ihren Elementbaum aufbauen, während der Rest passiert
    var fieldPrepare: (String) -> Void = { id in
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            FieldFinder.setTree(true, pid: app.processIdentifier)
        }
    }
    var fieldDone: (String) -> Void = { id in
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            FieldFinder.setTree(false, pid: app.processIdentifier)
        }
    }
    var modifiersDown: () -> Bool = {
        !CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
    }
    var type: (String, MacroRoute) async -> Void = { text, route in
        if route == .direct {
            if let pid = MacroIO.frontPID { await FieldFinder.insert(text, pid: pid) }
            return
        }
        let src = CGEventSource(stateID: .combinedSessionState)
        for ch in text {
            var units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                MacroIO.post(event, route)
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }
    var press: (MacroStep.Key, MacroRoute) -> Void = { key, route in
        switch key {
        case .tab: MacroIO.key(kVK_Tab, route)
        case .escape: MacroIO.key(kVK_Escape, route)
        case .up: MacroIO.key(kVK_UpArrow, route)
        case .down: MacroIO.key(kVK_DownArrow, route)
        case .left: MacroIO.key(kVK_LeftArrow, route)
        case .right: MacroIO.key(kVK_RightArrow, route)
        case .copy: MacroIO.key(kVK_ANSI_C, route, .maskCommand)
        case .selectAll: MacroIO.key(kVK_ANSI_A, route, .maskCommand)
        }
    }
    static var frontPID: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    static func post(_ event: CGEvent, _ route: MacroRoute) {
        if route == .system { event.post(tap: .cghidEventTap) } else if let pid = frontPID { event.postToPid(pid) }
    }

    static func key(_ code: Int, _ route: MacroRoute, _ flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            event.flags = flags
            post(event, route)
        }
    }
    /// Text einfügen und danach die vorige Zwischenablage zurücklegen
    var paste: (String, MacroRoute) async -> Void = { text, route in
        if route == .direct {
            if let pid = MacroIO.frontPID { await FieldFinder.insert(text, pid: pid) }
            return
        }
        let pb = NSPasteboard.general
        // Alles sichern, nicht nur Text – sonst wäre z. B. ein kopiertes Bild weg
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        // „Transient“: Verlauf von Nimble und andere Zwischenablage-Programme lassen den Eintrag aus
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transient)
        pb.writeObjects([item])
        let mine = pb.changeCount
        try? await Task.sleep(nanoseconds: 60_000_000)
        MacroIO.key(kVK_ANSI_V, route, .maskCommand)
        try? await Task.sleep(nanoseconds: 600_000_000)
        // Inzwischen etwas Neues kopiert? Dann nicht überschreiben
        guard pb.changeCount == mine, let first = saved.first else { return }
        first.setData(Data(), forType: transient)
        pb.clearContents()
        pb.writeObjects(saved)
    }
    var sleep: (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
}

/// Führt die Schritte eines Makros nacheinander aus und bricht bei jeder Unklarheit ab,
/// bevor Text in der falschen App landet.
@MainActor
final class MacroRunner {
    struct Failure: Error, Equatable { let text: String }

    var io = MacroIO()
    private(set) var running = false
    private var cancelled = false

    /// nil = fertig, sonst der Grund für den Abbruch
    func run(_ macro: Macro) async -> String? {
        guard !running else { return nil }
        running = true
        cancelled = false
        defer { running = false }
        do {
            try await perform(macro)
            return nil
        } catch {
            return (error as? Failure)?.text ?? error.localizedDescription
        }
    }

    func cancel() { cancelled = true }

    private func perform(_ macro: Macro) async throws {
        if let problem = macro.problem { throw Failure(text: problem) }
        if macro.needsAccessibility && !io.trusted() {
            throw Failure(text: "Makros brauchen zum Tippen und Einfügen die Freigabe „Bedienungshilfen“.")
        }
        var clip = io.clipboard()
        /// App, in der getippt werden darf. Wechselt sie unterwegs, bricht das Makro ab.
        var target: String?
        let ownID = Bundle.main.bundleIdentifier
        var wasRunning: [String: Bool] = [:]
        for step in macro.steps where step.kind == .waitForApp { wasRunning[step.bundleID] = io.isRunning(step.bundleID) }

        func checkTarget() throws {
            let front = io.frontApp()
            if let target, front != target { throw Failure(text: "Eine andere App kam nach vorn – abgebrochen.") }
            guard let front, front != ownID else {
                throw Failure(text: "Klick zuerst in die App, in der das Makro schreiben soll, und nimm dann das Kürzel.")
            }
            target = front
        }

        /// Nach „Eingabefeld ansteuern“ wird nur noch geschrieben, solange der Cursor in diesem Feld steht
        var fieldApp: String?
        defer { if let fieldApp { io.fieldDone(fieldApp) } }
        func checkField() async throws {
            guard fieldApp != nil else { return }
            if await io.fieldFocused() { return }
            guard await io.focusField() else { throw Failure(text: "Der Cursor steht nicht mehr im Eingabefeld – abgebrochen.") }
        }

        var route: MacroRoute = io.canPost() ? .system : .app
        /// Schreiben und nachsehen, ob sich im Feld etwas getan hat; sonst den nächsten Weg nehmen
        func deliver(_ send: (MacroRoute) async -> Void) async throws {
            guard fieldApp != nil, let before = await io.fieldState() else { await send(route); return }
            for next in MacroRoute.allCases.drop(while: { $0 != route }) {
                try checkTarget()
                await send(next)
                for _ in 0..<15 {
                    if let now = await io.fieldState(), now != before { route = next; return }
                    await io.sleep(0.08)
                }
            }
            throw Failure(text: "Der Text kam nicht an. Schalte Nimble in den Bedienungshilfen einmal aus und wieder ein und starte Nimble neu.")
        }

        try await releaseModifiers()
        if macro.steps.contains(where: { $0.kind == .focusField }) {
            for step in macro.steps where step.kind == .waitForApp { io.fieldPrepare(step.bundleID) }
        }
        for step in macro.steps {
            if cancelled { throw Failure(text: "Makro abgebrochen.") }
            switch step.kind {
            case .checkClipboard:
                let text = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { throw Failure(text: "In der Zwischenablage ist kein Text. Kopiere ihn zuerst.") }
                let part = step.text.trimmingCharacters(in: .whitespaces)
                if !part.isEmpty && text.range(of: part, options: .caseInsensitive) == nil {
                    throw Failure(text: "Die Zwischenablage enthält nicht „\(part)“.")
                }
            case .openLink:
                guard let url = MacroText.link(step.text, clipboard: clip), io.openLink(url) else {
                    throw Failure(text: "Der Link ließ sich nicht öffnen.")
                }
                target = nil
            case .openApp:
                guard io.openApp(step.bundleID) else { throw Failure(text: "„\(step.appName)“ ist nicht installiert.") }
                target = nil
            case .waitForApp:
                var waited = 0.0
                while io.frontApp() != step.bundleID || !io.isRunning(step.bundleID) {
                    if cancelled { throw Failure(text: "Makro abgebrochen.") }
                    if waited >= 15 { throw Failure(text: "„\(step.appName)“ kam nicht nach vorn.") }
                    await io.sleep(0.1)
                    waited += 0.1
                }
                // Frisch gestartet: Das Fenster ist da, der Inhalt lädt meist noch
                if wasRunning[step.bundleID] == false { await io.sleep(4) }
                target = step.bundleID
            case .focusField:
                try checkTarget()
                fieldApp = target
                guard await io.focusField() else {
                    throw Failure(text: "Das Eingabefeld wurde nicht gefunden. Es wurde nichts geschrieben.")
                }
            case .pause:
                await io.sleep(min(max(step.seconds, 0), 10))
            case .typeText:
                try await releaseModifiers()
                try checkTarget()
                try await checkField()
                try checkTarget()
                let text = MacroText.typed(step.text, clipboard: clip)
                try await deliver { await io.type(text, $0) }
            case .pasteText:
                try await releaseModifiers()
                try checkTarget()
                try await checkField()
                try checkTarget()
                let text = MacroText.fill(step.text, clipboard: clip)
                try await deliver { await io.paste(text, $0) }
            case .pressKey:
                try await releaseModifiers()
                try checkTarget()
                let before = io.clipboardCount()
                io.press(step.key, route == .system ? .system : .app)
                if step.key == .copy {
                    var waited = 0.0
                    while io.clipboardCount() == before {
                        if waited >= 1.5 { throw Failure(text: "Es war nichts markiert, das sich kopieren lässt.") }
                        await io.sleep(0.05)
                        waited += 0.05
                    }
                    clip = io.clipboard()
                } else {
                    await io.sleep(0.05)
                }
            case .unknown:
                throw Failure(text: "Ein Schritt stammt aus einer neueren Nimble-Version.")
            }
        }
    }

    /// Das Kürzel des Makros ist beim Start oft noch gedrückt – ⌃⌥⌘ würden sich in die Eingaben mischen
    private func releaseModifiers() async throws {
        var waited = 0.0
        while io.modifiersDown() {
            if waited >= 3 { throw Failure(text: "Bitte die Tasten des Kürzels loslassen.") }
            await io.sleep(0.03)
            waited += 0.03
        }
    }
}

/// Kürzel anmelden und Makros starten
@MainActor
final class MacroController {
    static let shared = MacroController()
    let runner = MacroRunner()
    private var signature = ""

    func sync(_ config: AppConfig) {
        let active = config.modules.macros ? config.macros.filter { $0.hotKey != nil } : []
        let sig = active.map { "\($0.id)-\($0.hotKey!.signature)" }.joined(separator: ",")
        guard sig != signature else { return }
        signature = sig
        if active.isEmpty {
            HotKeyManager.shared.clear(group: "macros")
        } else {
            HotKeyManager.shared.set(group: "macros", bindings: active.map { macro in
                let id = macro.id
                return .init(combo: macro.hotKey!) { MacroController.shared.start(id) }
            })
        }
    }

    /// Läuft schon eins, bricht ein zweiter Druck es ab
    func start(_ id: UUID) {
        guard !runner.running else { runner.cancel(); return }
        let config = DockStore.shared.config
        // Kachel im Dock, aber Modul aus oder Makro nicht (mehr) da
        guard config.modules.macros else {
            MacroNotice.show(title: "Makros sind ausgeschaltet", text: "Einschalten unter Einstellungen → Allgemein → Module.")
            return
        }
        guard let macro = config.macros.first(where: { $0.id == id }) else {
            MacroNotice.show(title: "Makro nicht gefunden", text: "Es gibt dieses Makro nicht mehr. Entferne die Kachel aus dem Dock.")
            return
        }
        Task { @MainActor in
            if let message = await runner.run(macro) { MacroNotice.show(title: macro.displayName, text: message) }
        }
    }
}

/// Kurzer Hinweis oben auf dem Bildschirm, wenn ein Makro nicht durchlief. Nimmt keinen Fokus weg.
@MainActor
enum MacroNotice {
    private static var panel: NSPanel?
    private static var hideTask: Task<Void, Never>?

    static func show(title: String, text: String) {
        hideTask?.cancel()
        panel?.orderOut(nil)

        let head = NSTextField(labelWithString: title)
        head.font = .systemFont(ofSize: 13, weight: .semibold)
        head.lineBreakMode = .byTruncatingTail
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 320
        body.isSelectable = false
        let stack = NSStackView(views: [head, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let back = NSVisualEffectView()
        back.material = .hudWindow
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 12
        back.layer?.masksToBounds = true
        back.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 352)
        ])

        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.contentView = back
        p.setContentSize(stack.fittingSize)
        let vf = NSScreen.visibleFrameUnderMouse
        p.setFrameOrigin(NSPoint(x: vf.midX - p.frame.width / 2, y: vf.maxY - p.frame.height - 24))
        p.orderFrontRegardless()
        panel = p
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
            panel = nil
        }
    }
}
