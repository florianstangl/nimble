import AppKit
import CoreAudio

/// Ein Mikrofon, wie macOS es meldet (CoreAudio, nur gelesen – nichts wird mitgehört)
struct MicDevice: Equatable {
    let id: AudioObjectID
    let name: String
    let transport: UInt32
    /// Eingestellt als Toneingabe von macOS
    let isDefault: Bool
    /// Nimmt gerade auf (irgendeine App nutzt es)
    let inUse: Bool
    /// Apps, die es gerade nutzen (soweit macOS das verrät)
    let apps: [String]

    /// SF-Symbol nach Anschlussart – wie im Ton-Menü von macOS
    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return name.localizedCaseInsensitiveContains("MacBook") ? "laptopcomputer" : "desktopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return name.localizedCaseInsensitiveContains("AirPods") ? "airpods" : "headphones"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            return "iphone"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return "waveform"
        default:
            return "mic.fill"
        }
    }
}

/// Liest Mikrofone und wer sie gerade nutzt; setzt die Toneingabe und ihre Lautstärke
enum MicAudio {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var a = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static var defaultInput: AudioObjectID? {
        ids(system, kAudioHardwarePropertyDefaultInputDevice).first.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    /// Alle Mikrofone in der Reihenfolge von macOS, ausgeblendete Hilfsgeräte nicht
    static func devices() -> [MicDevice] {
        let current = defaultInput
        let users = appsByDevice()
        return ids(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty,
                  uint(id, kAudioDevicePropertyIsHidden) != 1,
                  let name = string(id, kAudioObjectPropertyName),
                  !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            let apps = users[id] ?? []
            let running = uint(id, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
            return MicDevice(id: id, name: name, transport: uint(id, kAudioDevicePropertyTransportType) ?? 0,
                             isDefault: id == current, inUse: running || !apps.isEmpty, apps: apps)
        }
    }

    /// Welche App nimmt über welches Mikrofon auf (macOS 14.2+: Prozess-Objekte von CoreAudio, ohne Freigabe)
    static func appsByDevice() -> [AudioObjectID: [String]] {
        guard #available(macOS 14.2, *) else { return [:] }
        var result: [AudioObjectID: [String]] = [:]
        for process in ids(system, kAudioHardwarePropertyProcessObjectList)
        where uint(process, kAudioProcessPropertyIsRunningInput) == 1 {
            var pid: pid_t = 0
            var a = address(kAudioProcessPropertyPID)
            var size = UInt32(MemoryLayout<pid_t>.size)
            AudioObjectGetPropertyData(process, &a, 0, nil, &size, &pid)
            let name = appName(pid: pid, bundleID: string(process, kAudioProcessPropertyBundleID))
            for device in ids(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput) {
                if !(result[device] ?? []).contains(name) { result[device, default: []].append(name) }
            }
        }
        return result
    }

    /// Name der App, die hinter einem Prozess steht – Hilfsprozesse (Browser-Tabs, WebKit) zählen zu ihrer App
    static func appName(pid: pid_t, bundleID: String?) -> String {
        let owner = responsiblePID(pid) ?? pid
        if let app = NSRunningApplication(processIdentifier: owner), let name = app.localizedName {
            return cleaned(name)
        }
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return cleaned(name)
        }
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return cleaned(FileManager.default.displayName(atPath: url.path))
        }
        return bundleID ?? "Unbekannte App"
    }

    private static func cleaned(_ name: String) -> String {
        var n = (name.hasSuffix(".app") ? String(name.dropLast(4)) : name).replacingOccurrences(of: "\u{00AD}", with: "")
        if let r = n.range(of: " Helper") { n = String(n[..<r.lowerBound]) }
        return n
    }

    /// Die App, die macOS für einen Prozess verantwortlich hält (wie die Aktivitätsanzeige)
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = {
        guard let handle = dlopen(nil, RTLD_NOW),
              let sym = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard pid > 0, let fn = responsibleFn else { return nil }
        let owner = fn(pid)
        return owner > 0 ? owner : nil
    }

    /// Mikrofon als Toneingabe von macOS einstellen
    @discardableResult
    static func setDefaultInput(_ id: AudioObjectID) -> Bool {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        var value = id
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value) == noErr
    }

    // MARK: Eingangslautstärke

    /// Elemente, über die sich die Eingangslautstärke einstellen lässt: Hauptregler, sonst jeder Kanal
    private static func volumeElements(_ id: AudioObjectID) -> [AudioObjectPropertyElement] {
        func settable(_ element: AudioObjectPropertyElement) -> Bool {
            var a = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
            guard AudioObjectHasProperty(id, &a) else { return false }
            var ok: DarwinBoolean = false
            return AudioObjectIsPropertySettable(id, &a, &ok) == noErr && ok.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        return (1...8).map { AudioObjectPropertyElement($0) }.filter(settable)
    }

    /// 0…1, nil = Lautstärke lässt sich bei diesem Mikrofon nicht einstellen
    static func volume(_ id: AudioObjectID) -> Float? {
        guard let element = volumeElements(id).first else { return nil }
        var a = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func setVolume(_ id: AudioObjectID, _ volume: Float) {
        var value = Float32(min(max(volume, 0), 1))
        for element in volumeElements(id) {
            var a = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
            AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }
}

/// Mikrofon-Symbol in der Menüleiste: ein Klick zeigt alle Mikrofone – aufnehmende hell, die übrigen ausgegraut,
/// die Toneingabe von macOS mit gefülltem Kreis. Aufgebaut wie das Ton-Menü von macOS.
@MainActor
final class MicMenu: NSObject, NSMenuDelegate {
    static let shared = MicMenu()

    private var item: NSStatusItem?
    private var hotKeySignature = ""

    func sync(enabled: Bool, hotKey: HotKeyCombo? = nil) {
        let combo = enabled ? hotKey : nil
        let sig = combo.map(\.signature) ?? "none"
        if sig != hotKeySignature {
            hotKeySignature = sig
            if let combo {
                HotKeyManager.shared.set(group: "mic", bindings: [.init(combo: combo) { MicMenu.shared.open() }])
            } else {
                HotKeyManager.shared.clear(group: "mic")
            }
        }
        if enabled {
            guard item == nil else { return }
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            it.autosaveName = "NimbleMikrofon"   // Platz nach ⌘-Ziehen merken
            let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Mikrofon")
            image?.isTemplate = true
            it.button?.image = image
            it.button?.toolTip = "Mikrofon"
            let menu = NSMenu()
            menu.delegate = self
            it.menu = menu
            item = it
        } else if let it = item {
            NSStatusBar.system.removeStatusItem(it)
            item = nil
        }
    }

    /// Per Kürzel: am Symbol öffnen; ist es nicht zu sehen (zu volle Menüleiste, Kamera-Aussparung), an der Maus
    func open() {
        guard let item else { return }
        if let button = item.button, Self.isOnScreen(button) {
            button.performClick(nil)
        } else {
            // Eigenes Menü statt dem des Symbols – das Menü des Symbols schloss sich an der Maus manchmal gleich wieder
            let menu = NSMenu()
            menu.delegate = self
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    /// Liegt das Symbol sichtbar auf einem Bildschirm? macOS schiebt verdrängte Symbole aus dem Bild oder verdeckt sie.
    static func isOnScreen(_ button: NSStatusBarButton) -> Bool {
        guard let window = button.window, window.occlusionState.contains(.visible) else { return false }
        let frame = window.frame
        return NSScreen.screens.contains { screen in
            guard screen.frame.contains(frame) else { return false }
            // Kamera-Aussparung: liegt zwischen den beiden freien Bereichen oben links und oben rechts
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                let notch = (screen.frame.minX + left.width)...(screen.frame.maxX - right.width)
                if notch.contains(frame.midX) { return false }
            }
            return true
        }
    }

    // MARK: Menü

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { build(menu) }
    }

    private func build(_ menu: NSMenu) {
        menu.removeAllItems()
        let devices = MicAudio.devices()
        let current = devices.first(where: \.isDefault)

        let head = NSMenuItem()
        head.view = MicVolumeView(device: current)
        menu.addItem(head)
        menu.addItem(.separator())

        menu.addItem(Self.header("Eingang"))
        if devices.isEmpty {
            let none = NSMenuItem(title: "Kein Mikrofon gefunden", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for device in devices {
            let row = NSMenuItem(title: device.name, action: #selector(choose(_:)), keyEquivalent: "")
            row.target = self
            row.tag = Int(device.id)
            row.image = Self.badge(symbol: device.symbol, selected: device.isDefault)
            // Aufnehmende Mikrofone hell, alle anderen ausgegraut
            row.attributedTitle = NSAttributedString(string: device.name, attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: device.inUse ? NSColor.labelColor : NSColor.tertiaryLabelColor
            ])
            if device.inUse {
                let who = device.apps.isEmpty ? "Nimmt gerade auf" : "Nimmt auf · " + device.apps.joined(separator: ", ")
                if #available(macOS 14.4, *) { row.subtitle = who } else { row.toolTip = who }
            }
            if device.isDefault { row.setAccessibilityValueDescription("Ausgewählt") }
            menu.addItem(row)
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Ton-Einstellungen …", action: #selector(openSoundSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
    }

    private static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return .sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Runder Knopf mit Gerätesymbol – gefüllt in Akzentfarbe, wenn es die Toneingabe ist (wie im Ton-Menü)
    static func badge(symbol: String, selected: Bool) -> NSImage {
        let side: CGFloat = 26
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let fill: NSColor = selected ? .controlAccentColor : NSColor.labelColor.withAlphaComponent(0.12)
            fill.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                .applying(.init(paletteColors: [selected ? .white : .labelColor]))
            if let glyph = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil))?.withSymbolConfiguration(config) {
                let s = glyph.size
                glyph.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func choose(_ sender: NSMenuItem) {
        MicAudio.setDefaultInput(AudioObjectID(sender.tag))
    }

    @objc private func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Kopf des Menüs: „Mikrofon“ und – falls das Mikrofon es zulässt – die Eingangslautstärke
final class MicVolumeView: NSView {
    private let deviceID: AudioObjectID?

    init(device: MicDevice?) {
        deviceID = device?.id
        let volume = device.flatMap { MicAudio.volume($0.id) }
        let width: CGFloat = 300
        let height: CGFloat = volume == nil ? 28 : 58
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let title = NSTextField(labelWithString: "Mikrofon")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.frame = NSRect(x: 14, y: height - 24, width: width - 28, height: 18)
        addSubview(title)

        guard let volume else { return }
        let low = Self.icon("mic", size: 11)
        low.frame = NSRect(x: 14, y: 8, width: 16, height: 20)
        addSubview(low)
        let high = Self.icon("mic.fill", size: 15)
        high.frame = NSRect(x: width - 32, y: 8, width: 20, height: 20)
        addSubview(high)

        let slider = NSSlider(value: Double(volume), minValue: 0, maxValue: 1, target: self, action: #selector(changed(_:)))
        slider.isContinuous = true
        slider.controlSize = .regular
        slider.frame = NSRect(x: 34, y: 8, width: width - 72, height: 20)
        slider.setAccessibilityLabel("Eingangslautstärke")
        addSubview(slider)
    }

    required init?(coder: NSCoder) { nil }

    private static func icon(_ name: String, size: CGFloat) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        view.contentTintColor = .secondaryLabelColor
        view.imageScaling = .scaleNone
        return view
    }

    @objc private func changed(_ sender: NSSlider) {
        guard let deviceID else { return }
        MicAudio.setVolume(deviceID, sender.floatValue)
    }
}
