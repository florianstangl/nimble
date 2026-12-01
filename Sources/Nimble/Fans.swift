import IOKit

/// Ein Lüfter: aktuelle, kleinste und größte Drehzahl (Umdrehungen pro Minute)
struct FanReading: Equatable {
    var rpm: Double
    var min: Double
    var max: Double

    /// Auslastung 0…1 innerhalb der eigenen Spanne: kleinste Drehzahl (oder stehend) = 0, größte = 1
    var load: Double {
        guard rpm >= 1, max > min else { return 0 }
        return Swift.min(Swift.max((rpm - min) / (max - min), 0), 1)
    }
}

/// Liest die Lüfter über den Systemcontroller (SMC) – nur lesend, ohne Berechtigung.
/// Macs ohne Lüfter (z. B. MacBook Air) liefern eine leere Liste.
@MainActor
final class FanReader {
    static let shared = FanReader()

    private var connection: io_connect_t = 0
    private var unavailable = false

    /// Aufbau wie `SMCKeyData_t` im Systemcontroller (80 Byte; Füllbytes ausdrücklich, damit Swift nichts verschiebt)
    private struct KeyData {
        struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
        struct PowerLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
        struct KeyInfo { var size: UInt32 = 0, type: UInt32 = 0, attributes: UInt8 = 0, pad0: UInt8 = 0, pad1: UInt8 = 0, pad2: UInt8 = 0 }
        var key: UInt32 = 0
        var version = Version()
        var powerLimit = PowerLimit()
        var info = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    func read() -> [FanReading] {
        guard open() else { return [] }
        guard let count = value("FNum"), count > 0 else { return [] }
        return (0..<min(Int(count), 4)).compactMap { i in
            guard let rpm = value("F\(i)Ac") else { return nil }
            let lo = value("F\(i)Mn") ?? 0
            let hi = value("F\(i)Mx") ?? 0
            return FanReading(rpm: max(rpm, 0), min: lo, max: hi > lo ? hi : max(rpm, lo))
        }
    }

    private func open() -> Bool {
        if connection != 0 { return true }
        if unavailable { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        defer { if service != 0 { IOObjectRelease(service) } }
        guard service != 0, IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            connection = 0
            unavailable = true
            return false
        }
        return true
    }

    private func call(_ input: inout KeyData) -> KeyData? {
        var output = KeyData()
        var size = MemoryLayout<KeyData>.stride
        let r = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<KeyData>.stride, &output, &size)
        return r == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    /// Zahlenwert eines Schlüssels: `flt ` (Apple Silicon), `fpe2` (Intel), `ui8 `/`ui16`
    private func value(_ key: String) -> Double? {
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var ask = KeyData()
        ask.key = code
        ask.command = 9          // Angaben zum Schlüssel
        guard let info = call(&ask) else { return nil }
        var get = KeyData()
        get.key = code
        get.info.size = info.info.size
        get.command = 5          // Wert lesen
        guard let out = call(&get) else { return nil }
        let b = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(min(info.info.size, 32)))) }
        switch Self.typeName(info.info.type) {
        case "flt " where b.count >= 4:
            return Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24))
        case "fpe2" where b.count >= 2:
            return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case "ui8 " where b.count >= 1:
            return Double(b[0])
        case "ui16" where b.count >= 2:
            return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        default:
            return nil
        }
    }

    nonisolated private static func typeName(_ code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .ascii) ?? ""
    }
}
