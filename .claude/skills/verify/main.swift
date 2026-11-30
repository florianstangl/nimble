import AppKit
import SwiftUI

// Prüfprogramm: echte Dock-Fenster, aber leere Testdaten – nichts wird geladen oder gespeichert.
// Aufruf: V <szenario> <ausgabeordner>
MainActor.assumeIsolated {
    let args = CommandLine.arguments
    let scenario = args.count > 1 ? args[1] : "setup"
    let out = URL(fileURLWithPath: args.count > 2 ? args[2] : ".")

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let store = DockStore.shared
    store.savingEnabled = false
    store.config = AppConfig()

    switch scenario {
    case "title": store.config.globalStyle.showTitle = true
    case "big": store.config.globalStyle.iconSize = 64
    case "magnet": store.config.globalStyle.magnify = 1.6
    case "own":
        var own = DockConfig(name: "Eigenes", items: (0..<6).map { _ in DockItem(path: "/System/Applications/Notes.app") })
        own.kind = .bar
        own.orientation = .vertical
        let vf = NSScreen.visibleFrameUnderMouse
        own.originX = vf.minX + 8
        own.originY = vf.midY + 200
        store.config.docks = [own]
    default: break
    }

    let controller = DockController(store: store)
    controller.start()

    // Die echte Karte aus der Einrichtung, wie SetupView sie zeigt
    let card = DockSplitCard(store: store, controller: controller, openDockSettings: {}, inSetup: true)
        .padding(16).frame(width: 520)
    let host = NSHostingView(rootView: card)
    let win = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 520, height: 260),
                       styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = host
    win.orderFront(nil)

    @MainActor func snapshot(_ name: String) {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
    }

    @MainActor func findButton(_ title: String, in view: NSView) -> NSButton? {
        if let b = view as? NSButton, b.title == title { return b }
        for v in view.subviews { if let b = findButton(title, in: v) { return b } }
        return nil
    }

    /// Echten SwiftUI-Knopf über die Bedienungshilfen-Schnittstelle des eigenen Prozesses drücken
    @MainActor func pressAX(_ title: String, in element: Any, depth: Int = 0) -> Bool {
        guard depth < 40, let el = element as? NSAccessibilityProtocol else { return false }
        let label = (el.accessibilityLabel() ?? "") + "|" + (el.accessibilityTitle() ?? "")
        if el.accessibilityRole() == .button && label.contains(title) { return el.accessibilityPerformPress() }
        for child in el.accessibilityChildren() ?? [] where pressAX(title, in: child, depth: depth + 1) { return true }
        return false
    }

    @MainActor func report(_ label: String) {
        let vf = NSScreen.visibleFrameUnderMouse
        let panels = app.windows.compactMap { $0 as? DockPanel }.filter(\.isVisible)
        print("== \(label): Bildschirm sichtbar \(vf)")
        print("   gesperrt: \(store.config.docksLocked), Docks: \(store.config.docks.count)")
        var problems: [String] = []
        let docks = store.config.docks
        let named = panels.map { p -> (String, NSRect) in
            (docks.first { $0.id == p.dockID }?.name ?? "?", p.frame)
        }
        for d in store.config.docks {
            print("   \(d.name): Art \(d.kind) sichtbar \(d.visible) \(d.orientation == .vertical ? "senkrecht" : "waagerecht") Symbole \(d.items.count) Größe \(Int(store.effectiveStyle(for: d).iconSize)) eigenerStil \(!d.useGlobalStyle)")
        }
        for (i, (n, f)) in named.enumerated() {
            print("   Fenster \(n): x \(Int(f.minX))…\(Int(f.maxX)) y \(Int(f.minY))…\(Int(f.maxY)) (\(Int(f.width))×\(Int(f.height)))")
            if !vf.insetBy(dx: -0.5, dy: -0.5).contains(f) { problems.append("\(n) ragt hinaus") }
            for (m, g) in named[(i + 1)...] where f.intersects(g) { problems.append("\(n) überlappt \(m)") }
            let edge = min(f.minX - vf.minX, vf.maxX - f.maxX, f.minY - vf.minY, vf.maxY - f.maxY)
            if edge > 9 { problems.append("\(n) liegt nicht am Rand (\(Int(edge)) pt)") }
        }
        print("   Probleme: \(problems.isEmpty ? "keine" : problems.joined(separator: "; "))")
    }

    snapshot("\(scenario)-karte-vorher.png")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        func dump(_ e: Any, _ d: Int) {
            guard d < 12, let el = e as? NSAccessibilityProtocol else { return }
            print(String(repeating: " ", count: d) + "\(el.accessibilityRole()?.rawValue ?? "-") [\(el.accessibilityLabel() ?? "")] [\(el.accessibilityTitle() ?? "")]")
            for c in el.accessibilityChildren() ?? [] { dump(c, d + 1) }
        }
        if args.contains("dump") { dump(win, 0) }
        // Fenster genau so groß wie die Karte, dann echten Mausklick auf den Knopf schicken
        let fit = host.fittingSize
        win.setContentSize(fit)
        host.frame = NSRect(origin: .zero, size: fit)
        host.layoutSubtreeIfNeeded()
        let point = NSPoint(x: 80, y: fit.height - 28)   // Mitte von „macOS-Dock aufteilen“ (oben links in der Karte)
        let before = store.config.docks.count
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                win.sendEvent(e)
            }
        }
        if store.config.docks.count != before {
            print("Geklickt: echter Knopf „macOS-Dock aufteilen“ (Mausereignis an das Fenster)")
        } else if pressAX("macOS-Dock aufteilen", in: win) {
            print("Gedrückt: echter Knopf „macOS-Dock aufteilen“ (Bedienungshilfen, eigener Prozess)")
        } else if let b = findButton("macOS-Dock aufteilen", in: host) {
            print("Klick auf den echten Knopf „macOS-Dock aufteilen“")
            b.performClick(nil)
        } else {
            print("Knopf nicht als NSButton gefunden – rufe dieselbe Aktion auf wie der Knopf")
            SettingsTransfer.splitMacDock(controller: controller, lock: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            report("nach dem Aufteilen (\(scenario))")
            snapshot("\(scenario)-karte-nachher.png")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", out.appendingPathComponent("\(scenario)-bildschirm.png").path]
            try? task.run(); task.waitUntilExit()
            if scenario == "twice" {
                // zweites Aufteilen aus Einstellungen → Allgemein (ohne Sperre)
                SettingsTransfer.splitMacDock(controller: controller)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    report("zweites Aufteilen")
                    exit(0)
                }
            } else {
                exit(0)
            }
        }
    }
    app.run()
}
