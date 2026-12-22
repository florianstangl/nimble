import AppKit

/// Verwaltet die schwebenden Dock-Fenster und hält sie mit den Einstellungen synchron.
@MainActor
final class DockController: NSObject {
    private let store: DockStore
    private var panels: [UUID: DockPanel] = [:]
    private var popupShown: Set<UUID> = []
    /// Feste Docks, die per Tastenkürzel eingeblendet wurden – ein Klick daneben blendet sie wieder aus
    private var temporaryShown: Set<UUID> = []
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var ignoreMovesUntil = Date.distantPast
    private var syncScheduled = false
    /// Docks, die gerade aufgefächert sind (beim Einklapp-Modus)
    private var expanded: Set<UUID> = []

    /// Dock, das gerade in den Einstellungen bearbeitet wird: Es bleibt aufgeklappt, damit man
    /// Größe, Abstände und Kreis direkt sieht. nil = keins (Fenster zu oder anderer Reiter).
    var editingDockID: UUID? {
        didSet {
            guard editingDockID != oldValue else { return }
            if let old = oldValue { collapseNow(old) }
            if let id = editingDockID, let i = store.index(of: id) {
                let dock = store.config.docks[i]
                if dock.mode == .pinned, dock.visible, dock.collapse != .never { expand(id) }
            }
        }
    }
    private var collapseTasks: [UUID: Task<Void, Never>] = [:]
    /// „Symbole anordnen“: vorübergehend entsperrt, sperrt sich nach einer Weile ohne Maus an den Docks wieder
    private var relockTimer: Timer?
    private var lastArrangeActivity = Date()
    /// Bildschirm-Aufbau, dessen Anordnung gerade gilt (`ScreenSetup.key`)
    private(set) var screenSetup = ScreenSetup.currentKey
    private var hotKeySignature = ""
    /// Apps, die nach einem Klick gerade starten (Pfad → Klickzeit); ihr Symbol pulsiert, bis die App bereit ist
    private var launching: [String: Date] = [:]
    private var launchTimer: Timer?

    var openSettings: (@MainActor () -> Void)?
    /// Einstellungen am Reiter „Makros“ öffnen
    var openMacros: (@MainActor () -> Void)?
    /// Nach jeder Synchronisierung (für Menüleisten-Werte, Kachel, Zähler)
    var afterSync: (@MainActor () -> Void)?

    private struct ItemRef {
        let dockID: UUID
        let itemID: UUID
        var targetDockID: UUID? = nil
    }

    init(store: DockStore) {
        self.store = store
        super.init()
    }

    func start() {
        store.onChange = { [weak self] in self?.scheduleSync() }
        BadgeMonitor.shared.onChange = { [weak self] in self?.refreshRunning() }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(appsChanged(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        ws.addObserver(self, selector: #selector(appsChanged(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
        sync()
    }

    // MARK: Synchronisieren

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        Task { @MainActor [weak self] in
            self?.syncScheduled = false
            self?.sync()
        }
    }

    func sync(forcePosition: Bool = false) {
        // Modul „Docks“ ausgeschaltet → alles ausblenden, Kürzel und Hinweis-Punkte aus
        guard store.config.modules.docks else {
            for panel in panels.values { panel.orderOut(nil) }
            popupShown.removeAll()
            BadgeMonitor.shared.setEnabled(false)
            registerHotKeysIfNeeded()
            afterSync?()
            return
        }
        let docks = store.config.docks
        let ids = Set(docks.map(\.id))
        // Das bearbeitete Dock bleibt offen – auch wenn es gerade erst einklappbar gemacht wurde
        if let e = editingDockID, let d = docks.first(where: { $0.id == e }),
           d.mode == .pinned, d.visible, d.collapse != .never {
            expanded.insert(e)
        }

        for (id, panel) in Array(panels) where !ids.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
            popupShown.remove(id)
            temporaryShown.remove(id)
        }
        // Wieder ausgeblendet oder zum Pop-up geworden → nicht mehr „vorübergehend“
        temporaryShown = temporaryShown.filter { id in docks.contains { $0.id == id && $0.mode == .pinned && $0.visible } }

        for (index, dock) in docks.enumerated() {
            let panel = panels[dock.id] ?? makePanel(for: dock.id)
            panels[dock.id] = panel
            panel.isPopup = dock.mode == .popup
            // Docks an der Maus liegen immer vorn – „Auf dem Schreibtisch“ würde sie hinter Fenstern öffnen
            panel.level = (dock.level == .front || dock.mode == .popup) ? .floating : DockPanel.desktopLevel
            rebuild(panel: panel, dock: dock)

            switch dock.mode {
            case .pinned:
                popupShown.remove(dock.id)
                panel.alphaValue = 1
                if !usesFan(dock) {
                    place(panel: panel, dock: dock, index: index, force: forcePosition)
                }
                if dock.visible {
                    panel.orderFrontRegardless()
                } else {
                    panel.orderOut(nil)
                }
            case .popup:
                if !popupShown.contains(dock.id) { panel.orderOut(nil) }
            }
        }
        BadgeMonitor.shared.setEnabled(store.config.showBadges)
        refreshRunning()
        registerHotKeysIfNeeded()
        applyWiggle()
        rememberLayout()
        afterSync?()
    }

    private func makePanel(for id: UUID) -> DockPanel {
        let panel = DockPanel(dockID: id)
        let root = DockContainerView(empty: true)
        root.dockID = id
        panel.contentView = root
        root.onDrop = { [weak self] urls, index in self?.add(urls: urls, to: id, at: index) }
        root.onMoveItem = { [weak self] item, sourceID, index in
            self?.moveItem(item, from: sourceID, to: id, at: index)
        }
        root.onHover = { [weak self] inside in self?.hoverChanged(id, inside: inside) }
        root.onDragEnter = { [weak self] in self?.expandNow(id) }
        panel.onMoved = { [weak self] point in self?.saveOrigin(point, for: id) }
        return panel
    }

    private func rebuild(panel: DockPanel, dock: DockConfig, animate: Bool = false) {
        guard let root = panel.contentView as? DockContainerView else { return }
        if usesFan(dock) {
            rebuildFan(panel: panel, root: root, dock: dock)
            return
        }

        let style = store.effectiveStyle(for: dock)
        let size = CGFloat(style.iconSize)
        let horizontal = dock.orientation == .horizontal
        root.horizontal = horizontal

        let content = makeStack(dock: dock, style: style, size: size, horizontal: horizontal)

        let pad = CGFloat(style.padding)
        let fitting = content.fittingSize   // gleiche Regeln wie `barSize` – bei Änderungen beide anpassen
        let newSize = NSSize(width: ceil(fitting.width + pad * 2), height: ceil(fitting.height + pad * 2))

        // Feste Docks wachsen immer von ihrer gespeicherten Ecke aus (so „wandern“ sie beim Auf-/Zuklappen nicht)
        var topLeft = panel.topLeft
        if dock.mode == .pinned, let x = dock.originX, let y = dock.originY {
            topLeft = NSPoint(x: x, y: y)
        }
        var newFrame = NSRect(x: topLeft.x, y: topLeft.y - newSize.height, width: newSize.width, height: newSize.height)
        if animate, let screen = panel.screen ?? NSScreen.main {
            // Beim Auffächern am Bildschirmrand nicht hinausragen
            let vf = screen.visibleFrame
            newFrame.origin.x = min(max(newFrame.origin.x, vf.minX), vf.maxX - newFrame.width)
            newFrame.origin.y = min(max(newFrame.origin.y, vf.minY), vf.maxY - newFrame.height)
        }
        let background = DockBackgroundFactory.make(style: style, size: newSize)
        panel.suppressMoveCallback = true
        if !(animate && panel.isVisible) {
            panel.setFrame(newFrame, display: false)
        }
        root.setContent(background: background, content: content, padding: pad)
        root.applyMenu(dockMenu(dockID: dock.id))

        if animate && panel.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(newFrame, display: true)
            } completionHandler: {
                MainActor.assumeIsolated { panel.suppressMoveCallback = false }
            }
        } else {
            panel.suppressMoveCallback = false
        }

        panel.hasShadow = style.shadow && style.background != .none
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        panel.invalidateShadow()
    }

    /// Dock-Name über bzw. vor den Symbolen (Design → „Titel zeigen“)
    static func titleLabel(_ name: String) -> NSTextField {
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Größe einer offenen Leiste mit `count` Symbolen, so wie `rebuild` sie baut: Stapel aus Zellen
    /// (`IconView.cellSize`) mit Abstand, davor der Titel, ringsum der Rand. Mit Magnet-Effekt
    /// (`FanView.layout(.row)`) gilt dasselbe, nur ohne Titel. Trennstriche zählt sie nicht mit.
    static func barSize(name: String, count: Int, style: DockStyle, horizontal: Bool) -> NSSize {
        let cell = IconView.cellSize(CGFloat(style.iconSize))
        let spacing = CGFloat(style.spacing), pad = CGFloat(style.padding) * 2
        var along = CGFloat(count) * (horizontal ? cell.width : cell.height) + CGFloat(max(count - 1, 0)) * spacing
        var across = horizontal ? cell.height : cell.width
        if style.showTitle && !style.magnifies && count > 0 {
            // Titel plus eine Zelle wirklich im Stapel messen – das Label wird dort schmaler als allein
            let cellView = NSView()
            cellView.translatesAutoresizingMaskIntoConstraints = false
            cellView.widthAnchor.constraint(equalToConstant: cell.width).isActive = true
            cellView.heightAnchor.constraint(equalToConstant: cell.height).isActive = true
            let stack = NSStackView(views: [titleLabel(name), cellView])
            stack.orientation = horizontal ? .horizontal : .vertical
            stack.alignment = horizontal ? .centerY : .centerX
            stack.spacing = spacing
            let first = stack.fittingSize
            along += (horizontal ? first.width - cell.width : first.height - cell.height)
            across = horizontal ? first.height : first.width
        }
        return horizontal
            ? NSSize(width: ceil(along + pad), height: ceil(across + pad))
            : NSSize(width: ceil(across + pad), height: ceil(along + pad))
    }

    /// Rahmen der gerade sichtbaren Docks – damit neue Docks nicht darüber gelegt werden
    func visibleFrames(of ids: Set<UUID>) -> [NSRect] {
        ids.compactMap { panels[$0] }.filter(\.isVisible).map(\.frame)
    }

    private func makeStack(dock: DockConfig, style: DockStyle, size: CGFloat, horizontal: Bool) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = horizontal ? .horizontal : .vertical
        stack.alignment = horizontal ? .centerY : .centerX
        stack.spacing = CGFloat(style.spacing)

        if style.showTitle {
            stack.addArrangedSubview(Self.titleLabel(dock.name))
        }
        if dock.items.isEmpty {
            let hint = NSTextField(labelWithString: "Apps oder Ordner hierher ziehen")
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(hint)
        }
        for item in dock.items {
            stack.addArrangedSubview(makeEntry(item, dock: dock, style: style, size: size, horizontal: horizontal))
        }
        return stack
    }

    private func makeEntry(_ item: DockItem, dock: DockConfig, style: DockStyle, size: CGFloat, horizontal: Bool) -> NSView {
        if item.isSeparator {
            let sep = SeparatorView(item: item, horizontalDock: horizontal, length: size)
            sep.menu = dockMenu(dockID: dock.id, item: item)
            return sep
        }
        let icon = IconView(item: item, dockID: dock.id, size: size, zoom: CGFloat(style.iconZoom))
        icon.onClick = { [weak self] view in self?.iconClicked(view) }
        icon.onDraggedOut = { [weak self] view in self?.removeDraggedOut(view) }
        icon.menu = dockMenu(dockID: dock.id, item: item)
        return icon
    }

    // MARK: Fächer-Docks (einklappbar, rund)

    private func usesFan(_ dock: DockConfig) -> Bool {
        guard !dock.items.isEmpty else { return false }
        if dock.mode == .pinned && dock.collapse == .never && store.effectiveStyle(for: dock).magnifies { return true }
        return (dock.mode == .pinned && dock.collapse != .never) || (dock.mode == .popup && dock.expand == .radial)
    }

    private func collapsedArrangement(_ dock: DockConfig) -> FanArrangement {
        // Beim Kreis gibt es keine Richtung – der Stapel liegt dann waagerecht
        dock.collapse == .stack ? .pile(horizontal: dock.expand == .radial || dock.orientation == .horizontal) : .single
    }

    private func expandedArrangement(_ dock: DockConfig) -> FanArrangement {
        dock.expand == .radial ? .radial : .row(horizontal: dock.orientation == .horizontal)
    }

    private func currentArrangement(_ dock: DockConfig) -> FanArrangement {
        if dock.mode == .popup { return .radial }
        if dock.collapse == .never { return .row(horizontal: dock.orientation == .horizontal) }
        return expanded.contains(dock.id) ? expandedArrangement(dock) : collapsedArrangement(dock)
    }

    /// Hintergrund passend zur Anordnung: rund beim Kreis und beim Symbol
    private func fanBackground(style: DockStyle, arrangement: FanArrangement, size: NSSize, square: Bool = false) -> NSView {
        var s = style
        switch arrangement {
        case .single where square: s.cornerRadius = Double(min(size.width, size.height) * 0.3)
        case .radial, .single: s.cornerRadius = Double(min(size.width, size.height) / 2)
        default: break
        }
        let bg = DockBackgroundFactory.make(style: s, size: size)
        bg.frame = NSRect(origin: .zero, size: size)
        return bg
    }

    /// Reihe: Liegt der Stapel am Bildschirmrand, fächert sie zur freien Seite auf,
    /// statt verschoben zu werden – so bleibt der Stapel an seinem Platz.
    private func effectiveAnchorEnd(dock: DockConfig, panel: DockPanel, fan: FanView) -> Bool {
        guard dock.expand == .line else { return false }
        let wantsEnd = dock.anchor == .end
        guard dock.mode == .pinned, dock.collapse != .never else { return wantsEnd }
        let collapsedSize = fan.layout(for: collapsedArrangement(dock)).size
        let topLeft: NSPoint
        if let x = dock.originX, let y = dock.originY { topLeft = NSPoint(x: x, y: y) }
        else { topLeft = defaultTopLeft(for: panel, index: store.index(of: dock.id) ?? 0) }
        let f = NSRect(x: topLeft.x, y: topLeft.y - collapsedSize.height, width: collapsedSize.width, height: collapsedSize.height)
        guard let vf = (NSScreen.screens.first(where: { $0.visibleFrame.intersects(f) }) ?? NSScreen.main)?.visibleFrame else { return wantsEnd }
        let horizontal = dock.orientation == .horizontal
        let size = fan.layout(for: .row(horizontal: horizontal)).size
        if horizontal {
            let roomRight = vf.maxX - f.minX, roomLeft = f.maxX - vf.minX
            if wantsEnd, roomLeft < size.width, roomRight > roomLeft { return false }
            if !wantsEnd, roomRight < size.width, roomLeft > roomRight { return true }
        } else {
            let roomDown = f.maxY - vf.minY, roomUp = vf.maxY - f.minY
            if wantsEnd, roomUp < size.height, roomDown > roomUp { return false }
            if !wantsEnd, roomDown < size.height, roomUp > roomDown { return true }
        }
        return wantsEnd
    }

    /// Wo das eingeklappte Dock liegt (gespeicherte Ecke, sonst Standardplatz)
    private func collapsedFrame(dock: DockConfig, panel: DockPanel, fan: FanView) -> NSRect {
        let collapsedSize = fan.layout(for: collapsedArrangement(dock)).size
        var topLeft: NSPoint
        if let x = dock.originX, let y = dock.originY,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(x: x, y: y - collapsedSize.height,
                                                                                 width: collapsedSize.width, height: collapsedSize.height)) }) {
            topLeft = NSPoint(x: x, y: y)
        } else {
            topLeft = defaultTopLeft(for: panel, index: store.index(of: dock.id) ?? 0)
        }
        return NSRect(x: topLeft.x, y: topLeft.y - collapsedSize.height,
                      width: collapsedSize.width, height: collapsedSize.height)
    }

    /// Klappkreis am Bildschirmrand: Passt der volle Kreis nicht, fächert er als Halbkreis (am Rand)
    /// oder Viertelkreis (in der Ecke) zur freien Seite auf. Der Knopf bleibt dabei an seinem Platz.
    private func updateArc(dock: DockConfig, panel: DockPanel, fan: FanView) {
        fan.arc = nil
        guard dock.mode == .pinned, dock.collapse != .never, dock.expand == .radial else { return }
        let collapsed = collapsedFrame(dock: dock, panel: panel, fan: fan)
        guard let vf = (NSScreen.screens.first(where: { $0.visibleFrame.intersects(collapsed) }) ?? NSScreen.main)?.visibleFrame
        else { return }
        let c = NSPoint(x: collapsed.midX, y: collapsed.midY)
        func placed(_ l: FanLayout) -> NSRect {
            NSRect(x: c.x - l.center.x, y: c.y + l.center.y - l.size.height, width: l.size.width, height: l.size.height)
        }
        func fits(_ f: NSRect) -> Bool { vf.insetBy(dx: -1, dy: -1).contains(f) }

        var f = placed(fan.layout(for: .radial))
        if fits(f) { return }
        // Richtung weg von den Rändern (y zeigt im Dock nach unten)
        var dx: CGFloat = 0, dy: CGFloat = 0
        for _ in 0..<2 {
            if f.minX < vf.minX - 1 { dx = 1 } else if f.maxX > vf.maxX + 1 { dx = -1 }
            if f.maxY > vf.maxY + 1 { dy = 1 } else if f.minY < vf.minY - 1 { dy = -1 }
            guard dx != 0 || dy != 0 else { return }
            let mid = atan2(dy, dx)
            let span: CGFloat = (dx != 0 && dy != 0) ? .pi / 2 : .pi
            // Enden etwas einrücken, falls die äußersten Symbole sonst über den Rand ragen
            for step in 0...12 {
                let inset = span * 0.025 * CGFloat(step)
                fan.arc = FanArc(start: mid - span / 2 + inset, span: span - 2 * inset)
                f = placed(fan.layout(for: .radial))
                if fits(f) { return }
            }
            fan.arc = FanArc(start: mid - span / 2, span: span)
            f = placed(fan.layout(for: .radial))
        }
        // passt nirgends ganz (sehr viele Symbole): fanFrame schiebt den Rest in den Bildschirm
    }

    /// Fensterrahmen für eine Anordnung: eingeklappt an der gespeicherten Ecke,
    /// Reihe wächst von dort aus, Kreis um die Mitte des eingeklappten Docks.
    private func fanFrame(dock: DockConfig, panel: DockPanel, fan: FanView, arrangement: FanArrangement) -> NSRect {
        let size = fan.layout(for: arrangement).size
        if dock.mode == .popup {
            let c = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            return NSRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
        }
        let collapsedFrame = self.collapsedFrame(dock: dock, panel: panel, fan: fan)
        let topLeft = NSPoint(x: collapsedFrame.minX, y: collapsedFrame.maxY)
        var frame: NSRect
        switch arrangement {
        case .radial:
            // Mittelpunkt des Kreises (bzw. Halbkreises) genau auf der Mitte des eingeklappten Docks
            let center = fan.layout(for: .radial).center
            frame = NSRect(x: collapsedFrame.midX - center.x, y: collapsedFrame.midY + center.y - size.height,
                           width: size.width, height: size.height)
        case .row(let horizontal) where fan.anchorEnd:
            // eingeklappt liegt am Ende → nach links bzw. nach oben auffächern
            frame = horizontal
                ? NSRect(x: collapsedFrame.maxX - size.width, y: collapsedFrame.maxY - size.height, width: size.width, height: size.height)
                : NSRect(x: collapsedFrame.minX, y: collapsedFrame.minY, width: size.width, height: size.height)
        default:
            if let plate = fan.layout(for: arrangement).plate {
                // gespeicherte Ecke = Ecke der Platte
                frame = NSRect(x: topLeft.x - plate.minX, y: topLeft.y + plate.minY - size.height,
                               width: size.width, height: size.height)
                return frame
            }
            frame = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        }
        if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(collapsedFrame) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            frame.origin.x = min(max(frame.origin.x, vf.minX), vf.maxX - frame.width)
            frame.origin.y = min(max(frame.origin.y, vf.minY), vf.maxY - frame.height)
        }
        return frame
    }

    private func rebuildFan(panel: DockPanel, root: DockContainerView, dock: DockConfig) {
        let style = store.effectiveStyle(for: dock)
        let size = CGFloat(style.iconSize)
        let horizontal = dock.orientation == .horizontal
        root.horizontal = horizontal
        let entries = dock.items.map { makeEntry($0, dock: dock, style: style, size: size, horizontal: horizontal) }
        let fan = FanView(entries: entries, iconSize: size, spacing: CGFloat(style.spacing), padding: CGFloat(style.padding))
        fan.handle.color = NSColor(hex: dock.symbolHex) ?? .systemBlue
        fan.handle.symbol = dock.knobSymbol
        fan.knobScale = CGFloat(dock.knobScale)
        fan.handle.square = dock.expand == .line
        fan.radiusOverride = CGFloat(dock.radius)
        fan.anchorEnd = effectiveAnchorEnd(dock: dock, panel: panel, fan: fan)
        if dock.mode == .pinned && dock.collapse == .never {
            fan.magnify = CGFloat(style.magnify)
        }
        if dock.mode == .pinned {
            // weg vom Bildschirmrand wachsen (Magnet) bzw. abheben (Hover): unten → nach oben, rechts → nach links
            let tl: NSPoint
            if let x = dock.originX, let y = dock.originY { tl = NSPoint(x: x, y: y) } else { tl = defaultTopLeft(for: panel, index: store.index(of: dock.id) ?? 0) }
            let probe = NSRect(x: tl.x, y: tl.y - 10, width: 10, height: 10)
            let vf = (NSScreen.screens.first(where: { $0.visibleFrame.intersects(probe) }) ?? NSScreen.main)?.visibleFrame ?? .zero
            fan.growTowardStart = dock.orientation == .horizontal ? tl.y < vf.midY + vf.height * 0.25 : tl.x > vf.midX
        }
        if style.showTitle { fan.title = dock.name }
        fan.toolTip = dock.name

        updateArc(dock: dock, panel: panel, fan: fan)
        let arrangement = currentArrangement(dock)
        let frame = fanFrame(dock: dock, panel: panel, fan: fan, arrangement: arrangement)
        panel.suppressMoveCallback = true
        panel.setFrame(frame, display: false)
        panel.suppressMoveCallback = false
        let plate = fan.layout(for: arrangement).plate
        let background = fanBackground(style: style, arrangement: arrangement, size: plate?.size ?? frame.size,
                                       square: dock.expand == .line)
        root.setManualContent(background: background, fan: fan)
        if let plate {
            // Platte nur so groß wie die Reihe, der Rest des Fensters bleibt durchsichtig
            background.frame = NSRect(x: plate.minX, y: frame.height - plate.maxY, width: plate.width, height: plate.height)
        }
        root.applyMenu(dockMenu(dockID: dock.id))
        fan.apply(arrangement, animated: false)
        panel.hasShadow = style.shadow && style.background != .none
        root.displayIfNeeded()
        panel.invalidateShadow()
    }

    private var transitionTokens: [UUID: Int] = [:]

    /// Weicher Übergang zwischen zwei Anordnungen: Das Fenster wird kurz so groß wie beide zusammen,
    /// die Symbole gleiten an ihren neuen Platz, danach wird das Fenster auf die neue Größe gesetzt.
    private func transition(_ id: UUID, to arrangement: FanArrangement) {
        guard let index = store.index(of: id), let panel = panels[id],
              let root = panel.contentView as? DockContainerView, let fan = root.fan, panel.isVisible else {
            refresh(dockID: id, animate: false)
            return
        }
        let dock = store.config.docks[index]
        if arrangement == .radial { updateArc(dock: dock, panel: panel, fan: fan) }
        let style = store.effectiveStyle(for: dock)
        let duration: TimeInterval = 0.45
        let oldFrame = panel.frame
        let newFrame = fanFrame(dock: dock, panel: panel, fan: fan, arrangement: arrangement)
        let union = oldFrame.union(newFrame)
        let token = (transitionTokens[id] ?? 0) + 1
        transitionTokens[id] = token

        // Inhalte bleiben optisch an Ort und Stelle
        let oldOffset = NSPoint(x: oldFrame.minX - union.minX, y: union.maxY - oldFrame.maxY)
        let newOffset = NSPoint(x: newFrame.minX - union.minX, y: union.maxY - newFrame.maxY)
        let oldBgRect = NSRect(x: oldFrame.minX - union.minX, y: oldFrame.minY - union.minY,
                               width: oldFrame.width, height: oldFrame.height)
        let newBgRect = NSRect(x: newFrame.minX - union.minX, y: newFrame.minY - union.minY,
                               width: newFrame.width, height: newFrame.height)

        // Startzustand: Fenster so groß wie beide Anordnungen, alles an der alten Stelle – und das erst
        // wirklich anzeigen. Sonst beginnt die Bewegung an der Fensterkante (der Stapel springt zur Seite).
        panel.suppressMoveCallback = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(union, display: false)
        fan.frame = root.bounds
        fan.apply(fan.arrangement, offset: oldOffset, animated: false)
        root.currentBackground?.frame = oldBgRect
        CATransaction.commit()
        root.display()
        CATransaction.flush()

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)      // ein Bild später losgleiten
            guard let self, self.transitionTokens[id] == token else { return }
            let oldBg = root.currentBackground
            let newBg = self.fanBackground(style: style, arrangement: arrangement, size: newFrame.size,
                                           square: dock.expand == .line)
            newBg.frame = oldBgRect
            root.swapBackground(newBg, animated: true, duration: duration)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.2, 1.0)
                ctx.allowsImplicitAnimation = true
                newBg.animator().frame = newBgRect
                oldBg?.animator().frame = newBgRect
            }, completionHandler: nil)
            fan.apply(arrangement, offset: newOffset, animated: true, duration: duration)

            try? await Task.sleep(nanoseconds: UInt64((duration + FanView.maxStagger + 0.05) * 1_000_000_000))
            guard self.transitionTokens[id] == token else { return }
            panel.setFrame(newFrame, display: true)
            newBg.frame = root.bounds
            newBg.autoresizingMask = [.width, .height]
            fan.frame = root.bounds
            fan.apply(arrangement, animated: false)
            panel.suppressMoveCallback = false
            panel.invalidateShadow()
            self.refreshRunning()
        }
    }

    // MARK: Einklappen / Auffächern

    private func hoverChanged(_ id: UUID, inside: Bool) {
        guard let i = store.index(of: id),
              store.config.docks[i].collapse != .never,
              store.config.docks[i].mode == .pinned else { return }
        collapseTasks[id]?.cancel()
        collapseTasks[id] = nil
        if inside {
            guard !expanded.contains(id), mayExpandOnHover(id) else { return }
            // kurz warten: Wer das eingeklappte Dock nur verschieben will, hält die Maustaste schon gedrückt
            collapseTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled, !self.expanded.contains(id), self.mayExpandOnHover(id) else { return }
                guard NSEvent.pressedMouseButtons == 0 else { return }
                if let panel = self.panels[id], !NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) { return }
                self.expand(id)
            }
        } else {
            collapseTasks[id] = Task { @MainActor [weak self] in
                // Erst zuklappen, wenn die Maus 0,5 s am Stück draußen war (mit etwas Rand) –
                // verhindert das Hin- und Herspringen an den Kanten
                var outside: TimeInterval = 0
                while outside < 0.5 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard let self, !Task.isCancelled else { return }
                    if let panel = self.panels[id],
                       NSMouseInRect(NSEvent.mouseLocation, panel.frame.insetBy(dx: -14, dy: -14), false) {
                        outside = 0
                    } else {
                        outside += 0.1
                    }
                }
                guard let self, !Task.isCancelled, id != self.editingDockID else { return }
                self.expanded.remove(id)
                if let j = self.store.index(of: id), self.usesFan(self.store.config.docks[j]) {
                    self.transition(id, to: self.collapsedArrangement(self.store.config.docks[j]))
                } else {
                    self.refresh(dockID: id, animate: true)
                }
            }
        }
    }

    /// Beim Drüberfahren aufklappen? Nicht mit gedrückter ⌘-Taste (dann wird das Dock verschoben)
    /// und nicht, solange die Maus über einem anderen, gerade offenen Dock liegt (keine Kettenreaktion).
    private func mayExpandOnHover(_ id: UUID) -> Bool {
        if NSEvent.modifierFlags.contains(.command) { return false }
        let mouse = NSEvent.mouseLocation
        return !expanded.contains { other in
            other != id && (panels[other].map { NSMouseInRect(mouse, $0.frame, false) } ?? false)
        }
    }

    /// Aufklappen: Es ist immer nur ein Dock offen, und das offene liegt oben.
    private func expand(_ id: UUID) {
        guard let i = store.index(of: id), !expanded.contains(id) else { return }
        let dock = store.config.docks[i]
        for other in Array(expanded) where other != id && other != editingDockID { collapseNow(other) }
        collapseTasks[id]?.cancel()
        collapseTasks[id] = nil
        expanded.insert(id)
        panels[id]?.orderFrontRegardless()
        if usesFan(dock) { transition(id, to: expandedArrangement(dock)) } else { refresh(dockID: id, animate: true) }
    }

    private func collapseNow(_ id: UUID) {
        collapseTasks[id]?.cancel()
        collapseTasks[id] = nil
        guard expanded.remove(id) != nil, let j = store.index(of: id) else { return }
        let dock = store.config.docks[j]
        if usesFan(dock) { transition(id, to: collapsedArrangement(dock)) } else { refresh(dockID: id, animate: true) }
    }

    /// Sofort auffächern (z. B. wenn eine Datei über das eingeklappte Dock gezogen wird)
    private func expandNow(_ id: UUID) {
        guard let i = store.index(of: id), !expanded.contains(id) else { return }
        let dock = store.config.docks[i]
        guard dock.collapse != .never, dock.mode == .pinned else { return }
        expand(id)
    }

    private func refresh(dockID id: UUID, animate: Bool) {
        guard let index = store.index(of: id), let panel = panels[id] else { return }
        let dock = store.config.docks[index]
        rebuild(panel: panel, dock: dock, animate: animate)
        if !animate && !usesFan(dock) { place(panel: panel, dock: dock, index: index, force: false) }
        refreshRunning()
    }

    // MARK: Position

    private func place(panel: DockPanel, dock: DockConfig, index: Int, force: Bool) {
        var target: NSPoint
        if let x = dock.originX, let y = dock.originY {
            target = NSPoint(x: x, y: y)
        } else {
            target = defaultTopLeft(for: panel, index: index)
        }
        // Liegt das Dock auf keinem angeschlossenen Bildschirm, vorübergehend auf den Hauptbildschirm.
        // Die gespeicherte Position bleibt erhalten, damit es beim Wiederanschließen zurückkommt.
        let rect = NSRect(x: target.x, y: target.y - panel.frame.height,
                          width: panel.frame.width, height: panel.frame.height)
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
            target = defaultTopLeft(for: panel, index: index)
        }
        // Ragt das Dock über den Bildschirmrand (z. B. beim Auffächern), vorübergehend hineinschieben
        let w = panel.frame.width, h = panel.frame.height
        if let screen = NSScreen.screens.first(where: {
            $0.visibleFrame.intersects(NSRect(x: target.x, y: target.y - h, width: w, height: h))
        }) {
            let vf = screen.visibleFrame
            target.x = min(max(target.x, vf.minX), vf.maxX - w)
            target.y = min(max(target.y, vf.minY + h), vf.maxY)
        }
        let current = panel.topLeft
        if force || abs(current.x - target.x) > 0.5 || abs(current.y - target.y) > 0.5 {
            panel.setTopLeft(target)
        }
    }

    private func defaultTopLeft(for panel: DockPanel, index: Int) -> NSPoint {
        let vf = NSScreen.mainVisibleFrame
        let y = vf.maxY - 60 - CGFloat(index) * (panel.frame.height + 20)
        return NSPoint(x: vf.midX - panel.frame.width / 2, y: max(y, vf.minY + panel.frame.height))
    }

    private func saveOrigin(_ point: NSPoint, for id: UUID) {
        guard Date() > ignoreMovesUntil, let i = store.index(of: id) else { return }
        var point = point
        let dock = store.config.docks[i]
        if usesFan(dock), dock.mode == .pinned, dock.collapse == .never,
           let panel = panels[id], let fan = (panel.contentView as? DockContainerView)?.fan,
           let plate = fan.layout(for: fan.arrangement).plate {
            point = NSPoint(x: panel.frame.minX + plate.minX, y: panel.frame.maxY - plate.minY)
        } else if usesFan(dock), dock.mode == .pinned, expanded.contains(id),
           let panel = panels[id], let fan = (panel.contentView as? DockContainerView)?.fan {
            // Gespeichert wird immer die Ecke des eingeklappten Docks
            let c = fan.layout(for: collapsedArrangement(dock)).size
            let f = panel.frame
            switch expandedArrangement(dock) {
            case .radial:
                // Mitte des (Halb-)Kreises = Mitte des eingeklappten Docks
                let center = fan.layout(for: .radial).center
                point = NSPoint(x: f.minX + center.x - c.width / 2, y: f.maxY - center.y + c.height / 2)
            case .row(let horizontal) where fan.anchorEnd:
                point = horizontal ? NSPoint(x: f.maxX - c.width, y: f.maxY) : NSPoint(x: f.minX, y: f.minY + c.height)
            default:
                break
            }
        }
        if store.config.docks[i].originX == Double(point.x),
           store.config.docks[i].originY == Double(point.y) { return }
        store.config.docks[i].originX = Double(point.x)
        store.config.docks[i].originY = Double(point.y)
    }

    func move(dockID: UUID, to screen: NSScreen) {
        guard let i = store.index(of: dockID), let panel = panels[dockID] else { return }
        let vf = screen.visibleFrame
        store.config.docks[i].originX = Double(vf.midX - panel.frame.width / 2)
        store.config.docks[i].originY = Double(vf.maxY - 60)
        if store.config.docks[i].mode == .pinned { store.config.docks[i].visible = true }
        sync()
    }

    // MARK: Laufende Apps markieren

    @objc private func appsChanged(_ note: Notification) {
        updateLaunching()   // ruft refreshRunning auf
    }

    // MARK: Startende Apps

    /// Ab dieser Wartezeit pulsiert das Symbol – schnelle Starts bleiben ohne Animation
    private static let launchPulseDelay: TimeInterval = 0.4
    /// Spätestens dann hört das Pulsieren auf (App hängt oder meldet sich nie fertig)
    private static let launchTimeout: TimeInterval = 30

    private func beginLaunch(_ path: String) {
        launching[path] = Date()
        updateLaunching()
    }

    private func endLaunch(_ path: String) {
        launching[path] = nil
        updateLaunching()
    }

    /// Fertig gestartete oder zu lange startende Apps austragen, Symbole auffrischen, Prüfung weiterlaufen lassen
    private func updateLaunching() {
        if !launching.isEmpty {
            let ready = Set(NSWorkspace.shared.runningApplications.filter(\.isFinishedLaunching)
                .compactMap { $0.bundleURL?.standardizedFileURL.path })
            let now = Date()
            launching = launching.filter { !ready.contains($0.key) && now.timeIntervalSince($0.value) < Self.launchTimeout }
        }
        refreshRunning()
        if launching.isEmpty {
            launchTimer?.invalidate()
            launchTimer = nil
        } else if launchTimer == nil {
            // Erster Takt genau zur Pulsier-Schwelle, danach alle 0,25 s
            launchTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateLaunching() }
            }
            launchTimer?.fireDate = Date().addingTimeInterval(Self.launchPulseDelay)
        }
    }

    @objc private func screensChanged(_ note: Notification) {
        // macOS schiebt Fenster beim Ab-/Anstecken herum – diese Bewegungen nicht speichern
        ignoreMovesUntil = Date().addingTimeInterval(3)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.switchLayoutIfNeeded()
            self?.sync(forcePosition: true)
        }
    }

    private func refreshRunning() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap {
            $0.bundleURL?.standardizedFileURL.path
        })
        let now = Date()
        for (id, panel) in panels {
            guard let root = panel.contentView as? DockContainerView else { continue }
            var anyBadge = false
            for icon in root.iconViews {
                guard let item = icon.item, item.isApp else { continue }
                let path = item.url.standardizedFileURL.path
                icon.isRunning = running.contains(path)
                icon.isLaunching = launching[path].map { now.timeIntervalSince($0) >= Self.launchPulseDelay - 0.05 } ?? false
                icon.badge = store.config.showBadges ? BadgeMonitor.shared.badge(forAppPath: item.path) : nil
                if icon.badge != nil { anyBadge = true }
            }
            // Eingeklapptes Symbol: roter Punkt, wenn irgendeine App im Dock etwas Neues hat
            root.fan?.handle.hasBadge = anyBadge
            _ = id
        }
    }

    // MARK: Tastenkürzel

    private func registerHotKeysIfNeeded(force: Bool = false) {
        func sig(_ c: HotKeyCombo?) -> String { c?.signature ?? "none" }
        let enabled = store.config.modules.docks
        let signature = "\(enabled)|" + store.config.docks.map { "\($0.id.uuidString):\(sig($0.hotKey))" }.joined(separator: "|")
            + "#" + sig(store.config.toggleAllHotKey)
        guard force || signature != hotKeySignature else { return }
        hotKeySignature = signature

        guard enabled else {
            HotKeyManager.shared.clear(group: "docks")
            return
        }
        var bindings: [HotKeyManager.Binding] = []
        for dock in store.config.docks {
            guard let combo = dock.hotKey else { continue }
            let id = dock.id
            bindings.append(.init(combo: combo) { [weak self] in
                self?.toggleDock(id: id, temporary: true)
            })
        }
        if let combo = store.config.toggleAllHotKey {
            bindings.append(.init(combo: combo) { [weak self] in
                self?.toggleAll(temporary: true)
            })
        }
        HotKeyManager.shared.set(group: "docks", bindings: bindings)
    }

    /// Während in den Einstellungen ein Kürzel aufgenommen wird, sind alle Kürzel aus.
    func pauseHotKeys(_ paused: Bool) {
        HotKeyManager.shared.suspended = paused
    }

    // MARK: Ein- und ausblenden

    /// `temporary`: per Tastenkürzel eingeblendet → ein Klick daneben blendet das Dock wieder aus.
    /// Über das Menü oder die Einstellungen eingeblendete Docks bleiben dagegen stehen.
    func toggleDock(id: UUID, temporary: Bool) {
        guard let index = store.index(of: id) else { NSSound.beep(); return }
        let dock = store.config.docks[index]
        switch dock.mode {
        case .pinned:
            let show = !dock.visible
            store.config.docks[index].visible = show
            if show && temporary { temporaryShown.insert(id) } else { temporaryShown.remove(id) }
            sync()
            updateClickMonitors()
        case .popup:
            if popupShown.contains(dock.id) { hidePopup(dock.id) } else { showPopup(dock.id) }
        }
    }

    /// Ist irgendein Dock sichtbar, werden alle ausgeblendet – sonst alle festen eingeblendet.
    func toggleAll(temporary: Bool) {
        let anyVisible = store.config.docks.contains { $0.mode == .pinned && $0.visible } || !popupShown.isEmpty
        for id in Array(popupShown) { hidePopup(id) }
        var docks = store.config.docks
        for i in docks.indices where docks[i].mode == .pinned {
            docks[i].visible = !anyVisible
            if !anyVisible && temporary { temporaryShown.insert(docks[i].id) }
        }
        if anyVisible || !temporary { temporaryShown.removeAll() }
        store.config.docks = docks
        sync()
        updateClickMonitors()
    }

    /// Schalter „Immer sichtbar“ in den Einstellungen: dauerhaft, nie „vorübergehend“
    func setVisible(id: UUID, _ visible: Bool) {
        guard let i = store.index(of: id) else { return }
        temporaryShown.remove(id)
        store.config.docks[i].visible = visible
        updateClickMonitors()
    }

    /// Beim Beenden: vorübergehend eingeblendete Docks nicht als „sichtbar“ speichern
    func hideTemporaryDocks() {
        guard !temporaryShown.isEmpty else { return }
        for id in temporaryShown {
            if let i = store.index(of: id) { store.config.docks[i].visible = false }
        }
        temporaryShown.removeAll()
    }

    private func showPopup(_ id: UUID) {
        guard let panel = panels[id] else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        var x = mouse.x - panel.frame.width / 2
        var y = mouse.y + panel.frame.height / 2
        if let vf = screen?.visibleFrame {
            x = min(max(x, vf.minX + 8), vf.maxX - panel.frame.width - 8)
            y = min(max(y, vf.minY + panel.frame.height + 8), vf.maxY - 8)
        }
        panel.setTopLeft(NSPoint(x: x, y: y))
        if let fan = (panel.contentView as? DockContainerView)?.fan {
            // Rund: genau um den Mauszeiger, die Symbole fliegen aus der Mitte heraus
            var f = panel.frame
            f.origin = NSPoint(x: mouse.x - f.width / 2, y: mouse.y - f.height / 2)
            if let vf = screen?.visibleFrame {
                f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.width)
                f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - f.height)
            }
            panel.setFrame(f, display: false)
            fan.burstFromCenter()
            fan.apply(.radial, animated: true, duration: 0.32)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
        popupShown.insert(id)
        updateClickMonitors()
    }

    func hidePopup(_ id: UUID) {
        panels[id]?.orderOut(nil)
        popupShown.remove(id)
        updateClickMonitors()
    }

    // MARK: Klick daneben

    /// Klick-Wächter nur, solange ein Pop-up oder ein per Kürzel eingeblendetes Dock offen ist
    private func updateClickMonitors() {
        let needed = !popupShown.isEmpty || !temporaryShown.isEmpty
        if needed && outsideClickMonitor == nil {
            // Klick in einer anderen App
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.clickedOutside(in: nil) }
            }
            // Klick auf ein anderes Nimble-Dock (Einstellungsfenster & Co. zählen nicht)
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    if let panel = event.window as? DockPanel { self?.clickedOutside(in: panel) }
                }
                return event
            }
        } else if !needed {
            if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
            if let m = localClickMonitor { NSEvent.removeMonitor(m) }
            outsideClickMonitor = nil
            localClickMonitor = nil
        }
    }

    /// `panel`: das Nimble-Dock, in das geklickt wurde (nil = andere App). Dieses Dock bleibt offen.
    private func clickedOutside(in panel: DockPanel?) {
        for id in Array(popupShown) where id != panel?.dockID { hidePopup(id) }
        let toHide = temporaryShown.filter { $0 != panel?.dockID }
        guard !toHide.isEmpty else { return }
        for id in toHide {
            temporaryShown.remove(id)
            if let i = store.index(of: id) { store.config.docks[i].visible = false }
        }
        sync()
        updateClickMonitors()
    }

    // MARK: Klicks auf Symbole

    private func iconClicked(_ sender: IconView) {
        // Zusammengeklappter Stapel: Klick klappt auf statt eine App zu starten
        if sender.collapsedMode {
            expandNow(sender.dockID)
            return
        }
        guard let item = sender.item else { return }
        let panel = sender.window as? DockPanel

        if item.isFolder {
            // Ordner: Inhalt als Menü aufklappen
            let menu = FolderMenuProvider.shared.makeMenu(for: item.url)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        } else if item.isApp {
            sender.flashClick()
            // Läuft die App noch nicht fertig, pulsiert ihr Symbol bis zum Start (ein zweiter Klick ändert daran nichts)
            let path = item.url.standardizedFileURL.path
            let ready = NSWorkspace.shared.runningApplications.contains {
                $0.isFinishedLaunching && $0.bundleURL?.standardizedFileURL.path == path
            }
            if !ready && launching[path] == nil { beginLaunch(path) }
            NSWorkspace.shared.openApplication(at: item.url,
                                               configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard error != nil else { return }
                Task { @MainActor [weak self] in self?.endLaunch(path) }
            }
        } else if item.isMacro {
            sender.flashClick()
            // Kurz warten, damit ein Pop-up-Dock schon weg ist
            if let id = item.macroID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MacroController.shared.start(id) }
            }
        } else {
            sender.flashClick()
            NSWorkspace.shared.open(item.url)
        }
        if let panel, panel.isPopup { hidePopup(panel.dockID) }
        // Per Kürzel eingeblendetes Dock verschwindet nach dem Start einer App wieder (wie ein Pop-up)
        if let panel, !item.isFolder, temporaryShown.contains(panel.dockID) { clickedOutside(in: nil) }
    }

    // MARK: Hinzufügen

    func add(urls: [URL], to id: UUID, at index: Int? = nil) {
        guard let i = store.index(of: id) else { return }
        var items = store.config.docks[i].items
        var pos = min(max(index ?? items.count, 0), items.count)
        for url in urls {
            // Web-Link (aus dem Browser gezogen) oder Datei/App/Ordner
            let item = url.isFileURL ? DockItem(path: url.path) : DockItem.link(url.absoluteString)
            guard !items.contains(where: { $0.kind == item.kind && $0.path == item.path }) else { continue }
            items.insert(item, at: pos)
            pos += 1
        }
        store.config.docks[i].items = items
    }

    func add(macro: Macro, to id: UUID) {
        guard let i = store.index(of: id), !store.config.docks[i].items.contains(where: { $0.macroID == macro.id }) else { return }
        store.config.docks[i].items.append(.macro(macro))
    }

    /// Eintrag per Drag & Drop umsortieren oder in ein anderes Dock verschieben
    func moveItem(_ item: DockItem, from sourceID: UUID, to targetID: UUID, at index: Int) {
        guard let s = store.index(of: sourceID), let t = store.index(of: targetID) else { return }
        var docks = store.config.docks
        guard let current = docks[s].items.firstIndex(where: { $0.id == item.id }) else { return }
        let moved = docks[s].items.remove(at: current)
        var pos = index
        if s == t && current < index { pos -= 1 }
        if s != t && !moved.isSeparator && docks[t].items.contains(where: { $0.path == moved.path }) {
            store.config.docks = docks          // war schon im Ziel-Dock: nur aus der Quelle entfernen
            return
        }
        pos = min(max(pos, 0), docks[t].items.count)
        docks[t].items.insert(moved, at: pos)
        store.config.docks = docks
    }

    /// Symbol aus dem Dock herausgezogen und daneben losgelassen → entfernen (wie im echten Dock)
    private func removeDraggedOut(_ view: IconView) {
        guard let item = view.item, let i = store.index(of: view.dockID) else { return }
        // Liegt die Maus noch über einem Dock, nichts entfernen
        let mouse = NSEvent.mouseLocation
        if panels.values.contains(where: { $0.isVisible && NSMouseInRect(mouse, $0.frame, false) }) { return }
        _ = NSSound(named: "Pop")?.play()
        store.config.docks[i].items.removeAll { $0.id == item.id }
    }

    func addSeparator(to id: UUID, after itemID: UUID? = nil) {
        guard let i = store.index(of: id) else { return }
        if let itemID, let pos = store.config.docks[i].items.firstIndex(where: { $0.id == itemID }) {
            store.config.docks[i].items.insert(.separator(), at: pos + 1)
        } else {
            store.config.docks[i].items.append(.separator())
        }
    }

    func chooseApps(foldersOnly: Bool = false, _ completion: @escaping @MainActor ([URL]) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = !foldersOnly
        panel.canChooseDirectories = true
        panel.directoryURL = foldersOnly
            ? FileManager.default.homeDirectoryForCurrentUser
            : URL(fileURLWithPath: "/Applications")
        panel.prompt = "Hinzufügen"
        panel.message = foldersOnly ? "Ordner für das Dock auswählen" : "Apps, Ordner oder Dateien für das Dock auswählen"
        if panel.runModal() == .OK { completion(panel.urls) }
    }

    // MARK: Kontextmenüs

    /// Ein Menü für das ganze Dock – egal ob auf ein Symbol, einen Trennstrich, die Fläche oder den Knopf geklickt wird.
    /// Mit `item` kommen oben die Einträge für genau dieses Symbol dazu; der Rest ist immer gleich.
    private func dockMenu(dockID: UUID, item: DockItem? = nil) -> NSMenu {
        let menu = NSMenu()
        let locked = store.config.docksLocked
        let dock = store.index(of: dockID).map { store.config.docks[$0] }
        let ref = item.map { ItemRef(dockID: dockID, itemID: $0.id) }

        func entry(_ title: String, _ action: Selector, _ object: Any?, in target: NSMenu? = nil) {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
            mi.target = self
            mi.representedObject = object
            (target ?? menu).addItem(mi)
        }

        // 1. Das angeklickte Symbol (Apps: oben Öffnen bzw. Ausblenden/Beenden, beim Öffnen passend eingesetzt)
        if let item, let ref {
            if item.isApp { AppMenuSection.attach(to: menu, appURL: item.url) }
            if item.isMacro {
                if store.config.modules.macros { entry("Makro bearbeiten …", #selector(editMacro(_:)), ref) }
                entry("Symbol ändern …", #selector(editLink(_:)), ref)
            } else if item.isLink {
                entry("Link bearbeiten …", #selector(editLink(_:)), ref)
            } else if !item.isSeparator {
                entry("Im Finder zeigen", #selector(revealItem(_:)), ref)
            }
            if !locked {
                let others = store.config.docks.filter { $0.id != dockID }
                if !others.isEmpty && !item.isSeparator {
                    let sub = NSMenu()
                    for other in others {
                        entry(other.name, #selector(moveItemToDock(_:)),
                              ItemRef(dockID: dockID, itemID: item.id, targetDockID: other.id), in: sub)
                    }
                    let parent = NSMenuItem(title: "In anderes Dock verschieben", action: nil, keyEquivalent: "")
                    parent.submenu = sub
                    menu.addItem(parent)
                }
                entry(item.isSeparator ? "Trennstrich entfernen" : "Aus Dock entfernen", #selector(removeItem(_:)), ref)
            }
            // Gesperrter Trennstrich hat keine eigenen Einträge – dann kein Strich ganz oben
            if !menu.items.isEmpty || item.isApp { menu.addItem(.separator()) }
        }

        // 2. Hinzufügen (geht auch gesperrt – die Sperre schützt nur vor Verrutschen und Entfernen)
        let add = NSMenu()
        entry("App …", #selector(addViaPanel(_:)), dockID, in: add)
        entry("Link …", #selector(addLink(_:)), dockID, in: add)
        if store.config.modules.macros {
            let sub = NSMenu()
            for macro in store.config.macros {
                let there = dock?.items.contains { $0.macroID == macro.id } == true
                entry(macro.displayName, #selector(addMacro(_:)), [dockID, macro.id], in: sub)
                if there { sub.items.last?.state = .on; sub.items.last?.action = nil }
            }
            if !store.config.macros.isEmpty { sub.addItem(.separator()) }
            entry("Neues Makro …", #selector(newMacro(_:)), nil, in: sub)
            let parent = NSMenuItem(title: "Makro", action: nil, keyEquivalent: "")
            parent.submenu = sub
            add.addItem(parent)
        }
        add.addItem(.separator())
        let fm = FileManager.default
        let folders: [(String, URL?)] = [
            ("Dokumente", fm.urls(for: .documentDirectory, in: .userDomainMask).first),
            ("Downloads", fm.urls(for: .downloadsDirectory, in: .userDomainMask).first),
            ("Schreibtisch", fm.urls(for: .desktopDirectory, in: .userDomainMask).first),
            ("Benutzerordner", fm.homeDirectoryForCurrentUser)
        ]
        for (title, url) in folders {
            guard let url else { continue }
            entry("Ordner „\(title)“", #selector(addQuickFolder(_:)), [dockID.uuidString, url.path], in: add)
        }
        entry("Anderer Ordner …", #selector(addFolderViaPanel(_:)), dockID, in: add)
        if dock?.kind.isCircle != true {
            add.addItem(.separator())
            // Auf einem Symbol: direkt dahinter, sonst ans Ende
            if let ref, !locked {
                entry("Trennstrich", #selector(insertSeparatorAfter(_:)), ref, in: add)
            } else {
                entry("Trennstrich", #selector(appendSeparator(_:)), dockID, in: add)
            }
        }
        let addParent = NSMenuItem(title: "Hinzufügen", action: nil, keyEquivalent: "")
        addParent.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addParent.submenu = add
        menu.addItem(addParent)
        menu.addItem(.separator())

        // 3. Das Dock
        if let level = levelItem(dockID: dockID) { menu.addItem(level) }
        menu.addItem(lockItem())
        entry("Dock ausblenden", #selector(hideDock(_:)), dockID)
        entry("Dock-Einstellungen …", #selector(showSettings(_:)), dockID)
        menu.addItem(Guide.menuItem("docks"))
        return menu
    }

    private func locate(_ sender: NSMenuItem) -> (dock: Int, item: Int, ref: ItemRef)? {
        guard let ref = sender.representedObject as? ItemRef,
              let d = store.index(of: ref.dockID),
              let i = store.config.docks[d].items.firstIndex(where: { $0.id == ref.itemID }) else { return nil }
        return (d, i, ref)
    }

    @objc private func moveItemToDock(_ sender: NSMenuItem) {
        guard let loc = locate(sender),
              let targetID = loc.ref.targetDockID,
              let t = store.index(of: targetID) else { return }
        var docks = store.config.docks
        let item = docks[loc.dock].items.remove(at: loc.item)
        if item.isSeparator || !docks[t].items.contains(where: { $0.path == item.path }) {
            docks[t].items.append(item)
        }
        store.config.docks = docks
    }

    @objc private func insertSeparatorAfter(_ sender: NSMenuItem) {
        guard let loc = locate(sender) else { return }
        addSeparator(to: loc.ref.dockID, after: loc.ref.itemID)
    }

    @objc private func revealItem(_ sender: NSMenuItem) {
        guard let loc = locate(sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([store.config.docks[loc.dock].items[loc.item].url])
    }

    @objc private func removeItem(_ sender: NSMenuItem) {
        guard let loc = locate(sender) else { return }
        store.config.docks[loc.dock].items.remove(at: loc.item)
    }

    private func dockIndex(_ sender: NSMenuItem) -> Int? {
        guard let id = sender.representedObject as? UUID else { return nil }
        return store.index(of: id)
    }

    @objc private func addViaPanel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        chooseApps { [weak self] urls in self?.add(urls: urls, to: id) }
    }

    @objc private func addFolderViaPanel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        chooseApps(foldersOnly: true) { [weak self] urls in self?.add(urls: urls, to: id) }
    }

    @objc private func addQuickFolder(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let id = UUID(uuidString: pair[0]) else { return }
        add(urls: [URL(fileURLWithPath: pair[1])], to: id)
    }

    @objc private func appendSeparator(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        addSeparator(to: id)
    }

    /// „Dock in den Hintergrund“ bzw. „… in den Vordergrund“ – je nachdem, wo das Dock gerade liegt.
    /// Pop-up-Docks liegen immer vorn und bekommen keinen Eintrag.
    private func levelItem(dockID: UUID) -> NSMenuItem? {
        guard let dock = store.index(of: dockID).map({ store.config.docks[$0] }), dock.mode != .popup else { return nil }
        let front = dock.level == .front
        let mi = NSMenuItem(title: front ? "Dock in den Hintergrund" : "Dock in den Vordergrund",
                            action: #selector(toggleLevel(_:)), keyEquivalent: "")
        mi.target = self
        mi.representedObject = dockID
        mi.image = NSImage(systemSymbolName: front ? "square.3.layers.3d.bottom.filled" : "square.3.layers.3d.top.filled",
                           accessibilityDescription: nil)
        return mi
    }

    @objc private func toggleLevel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID ?? (sender.representedObject as? ItemRef)?.dockID,
              let i = store.index(of: id) else { return }
        store.config.docks[i].level = store.config.docks[i].level == .front ? .desktop : .front
    }

    /// Liegt mindestens ein festes Dock vor den Fenstern? (für „Alle Docks in den Hintergrund“ im Nimble-Menü)
    var anyPinnedDockInFront: Bool {
        store.config.docks.contains { $0.mode == .pinned && $0.level == .front }
    }

    /// Alle festen Docks in den Hintergrund bzw. alle wieder nach vorn
    func setAllPinnedLevels(_ level: DockLevel) {
        var docks = store.config.docks
        for i in docks.indices where docks[i].mode == .pinned { docks[i].level = level }
        store.config.docks = docks
    }

    @objc private func hideDock(_ sender: NSMenuItem) {
        guard let i = dockIndex(sender) else { return }
        let dock = store.config.docks[i]
        if dock.mode == .popup {
            hidePopup(dock.id)
        } else {
            store.config.docks[i].visible = false
        }
        sync()
    }

    /// Gesperrt (Standard): „Symbole anordnen“ entsperrt vorübergehend; entsperrt: „Fertig – Docks sperren“
    private func lockItem() -> NSMenuItem {
        let mi = NSMenuItem(title: lockTitle, action: #selector(toggleLock(_:)), keyEquivalent: "")
        mi.target = self
        mi.image = NSImage(systemSymbolName: lockSymbol, accessibilityDescription: nil)
        return mi
    }

    /// Für Rechtsklick- und Menüleisten-Menü gleich
    var lockTitle: String { store.config.docksLocked ? "Symbole anordnen" : "Fertig – Docks sperren" }
    var lockSymbol: String { store.config.docksLocked ? "hand.draw" : "lock.fill" }

    @objc func toggleLock(_ sender: Any?) {
        if store.config.docksLocked { startArranging() } else { lockDocks() }
    }

    // MARK: Symbole anordnen

    /// Entsperrt die Docks zum Umordnen. Die Symbole wackeln leicht; ist die Maus eine Weile nicht an den Docks,
    /// sperrt Nimble sie von selbst wieder.
    func startArranging() {
        lastArrangeActivity = Date()
        relockTimer?.invalidate()
        relockTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRelock() }
        }
        store.config.docksLocked = false
    }

    func lockDocks() {
        stopArranging()
        store.config.docksLocked = true
    }

    /// Dauerhaft entsperrt (Schalter in den Einstellungen) – nicht von selbst wieder sperren
    func stopArranging() {
        relockTimer?.invalidate()
        relockTimer = nil
        if store.config.docksLocked == false { applyWiggle() }
    }

    static let relockAfter: TimeInterval = 45

    private func checkRelock() {
        guard !store.config.docksLocked else { stopArranging(); return }
        let mouse = NSEvent.mouseLocation
        if panels.values.contains(where: { $0.isVisible && $0.frame.insetBy(dx: -40, dy: -40).contains(mouse) }) {
            lastArrangeActivity = Date()
        } else if Date().timeIntervalSince(lastArrangeActivity) > Self.relockAfter {
            lockDocks()
        }
    }

    private var arranging: Bool { relockTimer != nil && !store.config.docksLocked }

    /// Wackelnde Symbole zeigen: Jetzt lässt sich umordnen (nicht bei „Bewegung reduzieren“)
    private func applyWiggle() {
        let on = arranging && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func walk(_ v: NSView) {
            if let icon = v as? IconView { icon.isWiggling = on }
            v.subviews.forEach(walk)
        }
        for panel in panels.values { if let root = panel.contentView { walk(root) } }
    }

    // MARK: Anordnung je Bildschirm-Aufbau

    /// Merkt sich nach jeder Änderung Lage, Sichtbarkeit und Ebene der festen Docks für den aktuellen Aufbau.
    /// Nicht, solange ein Bildschirmwechsel noch aussteht – sonst landen alte Lagen beim neuen Aufbau.
    private func rememberLayout() {
        guard store.config.layoutPerScreen, ScreenSetup.currentKey == screenSetup else { return }
        let layout = ScreenSetup.layout(for: store.config.docks)
        if store.config.screenLayouts[screenSetup] != layout { store.config.screenLayouts[screenSetup] = layout }
    }

    /// Bildschirm an- oder abgesteckt: gespeicherte Anordnung laden; ist der Aufbau neu, die Docks vom
    /// verschwundenen Bildschirm an dieselbe Stelle des neuen holen – hinter die Fenster, damit sie nichts verdecken
    private func switchLayoutIfNeeded() {
        let key = ScreenSetup.currentKey
        guard key != screenSetup else { return }
        let previous = store.config.screenLayouts[screenSetup]
        screenSetup = key
        guard store.config.layoutPerScreen else { return }
        var docks = store.config.docks
        ScreenSetup.apply(saved: store.config.screenLayouts[key], previous: previous, to: &docks, screens: ScreenSetup.areas)
        ignoreMovesUntil = Date().addingTimeInterval(3)
        store.config.docks = docks
    }

    /// Anordnung eines anderen Aufbaus übernehmen (Menü „Bildschirm-Profil“) – Lagen werden auf die
    /// aktuellen Bildschirme übertragen
    func applyLayout(key: String) {
        guard key != screenSetup, let source = store.config.screenLayouts[key] else { return }
        var docks = store.config.docks
        ScreenSetup.adopt(source, to: &docks, screens: ScreenSetup.areas, keepLevel: true)
        ignoreMovesUntil = Date().addingTimeInterval(1)
        store.config.docks = docks
        sync(forcePosition: true)
    }

    /// Gespeicherte Anordnungen: aktuelle zuerst, dann nach Namen
    var savedLayouts: [(key: String, name: String, current: Bool)] {
        store.config.screenLayouts
            .map { (key: $0.key, name: $0.value.name, current: $0.key == screenSetup) }
            .sorted { $0.current != $1.current ? $0.current : $0.name < $1.name }
    }

    @objc private func editLink(_ sender: NSMenuItem) {
        guard let loc = locate(sender) else { return }
        let item = store.config.docks[loc.dock].items[loc.item]
        SettingsSelection.shared.id = loc.ref.dockID
        openSettings?()
        LinkEditing.shared.begin(dockID: loc.ref.dockID, item: item)
    }

    @objc private func editMacro(_ sender: NSMenuItem) {
        guard let loc = locate(sender) else { return }
        MacroSelection.shared.id = store.config.docks[loc.dock].items[loc.item].macroID
        openMacros?()
    }

    @objc private func addMacro(_ sender: NSMenuItem) {
        guard let ids = sender.representedObject as? [UUID], ids.count == 2,
              let macro = store.config.macros.first(where: { $0.id == ids[1] }) else { return }
        add(macro: macro, to: ids[0])
    }

    @objc private func newMacro(_ sender: NSMenuItem) { openMacros?() }

    @objc private func addLink(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        SettingsSelection.shared.id = id
        openSettings?()
        LinkEditing.shared.begin(dockID: id)
    }

    @objc private func showSettings(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { SettingsSelection.shared.id = id }
        openSettings?()
    }
}
