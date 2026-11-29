import AppKit
import Carbon

/// Ausschneiden im Finder: ⌘X merkt die markierten Dateien vor (der Finder kopiert sie dafür mit ⌘C),
/// ⌘V im Zielordner verschiebt sie dann (Nimble drückt dafür „Objekt hierher bewegen“, ⌥⌘V).
/// Nur wenn der Finder vorne ist und kein Textfeld (z. B. Umbenennen) den Fokus hat.
/// Braucht „Bedienungshilfen“ (Event-Tap), wie das direkte Einfügen der Zwischenablage.
@MainActor
final class FinderCut {
    static let shared = FinderCut()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    private var wanted = false
    /// Stand der Zwischenablage nach dem Ausschneiden – nur dieser Inhalt wird mit ⌘V verschoben
    private var cutCount: Int?
    /// Tasten, deren Loslassen verschluckt wird (der Druck wurde schon ersetzt)
    private var swallowedUps = Set<Int64>()
    /// Kennung an selbst erzeugten Tastendrücken, damit der Tap sie durchlässt
    fileprivate static let marker: Int64 = 0x446F_7374   // „Nimble“

    var isActive: Bool { tap != nil }

    func update(enabled: Bool) {
        wanted = enabled
        if enabled { installTap() } else { removeTap() }
    }

    private func installTap() {
        guard tap == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                          callback: finderCutTapCallback, userInfo: nil) else {
            scheduleRetry()   // ohne „Bedienungshilfen“ geht es nicht
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        retryTimer?.invalidate()
        retryTimer = nil
    }

    private func removeTap() {
        retryTimer?.invalidate()
        retryTimer = nil
        cutCount = nil
        swallowedUps.removeAll()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let me = FinderCut.shared
                guard me.wanted else { me.retryTimer?.invalidate(); me.retryTimer = nil; return }
                if AXIsProcessTrusted() { me.installTap() }
            }
        }
    }

    // MARK: Tasten

    /// true = Ereignis verschlucken
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .keyUp, .keyDown:
            // Selbst erzeugte Tasten immer durchlassen
            if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return false }
            if type == .keyUp {
                return swallowedUps.remove(event.getIntegerValueField(.keyboardEventKeycode)) != nil
            }
        default:
            return false
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard code == Int64(kVK_ANSI_X) || code == Int64(kVK_ANSI_V) else { return false }
        let mods = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        guard mods == .maskCommand, event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              let finder = Self.frontFinder(), !Self.textHasFocus(in: finder) else { return false }

        let pb = NSPasteboard.general
        if code == Int64(kVK_ANSI_X) {
            // ⌘X → ⌘C; danach prüfen, ob der Finder wirklich Dateien kopiert hat
            let before = pb.changeCount
            swallowedUps.insert(code)
            Self.post(CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                MainActor.assumeIsolated { FinderCut.shared.checkCut(after: before) }
            }
            return true
        }
        // ⌘V: nur wenn noch genau das Ausgeschnittene in der Zwischenablage liegt
        guard let cut = cutCount, cut == pb.changeCount else { return false }
        cutCount = nil
        swallowedUps.insert(code)
        Self.post(CGKeyCode(kVK_ANSI_V), flags: [.maskCommand, .maskAlternate])
        return true
    }

    private func checkCut(after before: Int) {
        let pb = NSPasteboard.general
        guard pb.changeCount != before,
              let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !files.isEmpty else { cutCount = nil; return }
        cutCount = pb.changeCount
        let what = files.count == 1 ? "„\(files[0].lastPathComponent)“" : "\(files.count) Objekte"
        CutHint.show("\(what) ausgeschnitten – mit ⌘V im Zielordner verschieben")
    }

    private static func frontFinder() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.finder" else { return nil }
        return app
    }

    /// Umbenennen, Suchfeld, Pfadeingabe: dort gelten ⌘X/⌘V für Text
    private static func textHasFocus(in app: NSRunningApplication) -> Bool {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXRoleAttribute as CFString, &role)
        let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        return textRoles.contains(role as? String ?? "")
    }

    private static func post(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            e.post(tap: .cghidEventTap)
        }
    }
}

/// C-Rückruf des Event-Taps (läuft auf dem Haupt-Runloop)
private func finderCutTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let swallow = MainActor.assumeIsolated { FinderCut.shared.handle(type: type, event: event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Kurzer, ruhiger Hinweis unten in der Bildschirmmitte (verschwindet von selbst)
@MainActor
enum CutHint {
    private static var panel: NSPanel?
    private static var hideTask: Task<Void, Never>?

    static func show(_ text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        let size = label.fittingSize
        let width = min(size.width + 36, 560)
        let frame = NSRect(x: 0, y: 0, width: width, height: 36)

        let p = panel ?? {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            return p
        }()
        panel = p
        let bg = NSVisualEffectView(frame: frame)
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.maskImage = FileShelf.roundedMask(radius: 10)
        label.frame = NSRect(x: 18, y: (36 - size.height) / 2, width: width - 36, height: size.height)
        bg.addSubview(label)
        p.contentView = bg
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            p.setFrame(NSRect(x: vf.midX - width / 2, y: vf.minY + 90, width: width, height: 36), display: true)
        }
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled, let p = panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                p.animator().alphaValue = 0
            }, completionHandler: nil)
        }
    }
}
