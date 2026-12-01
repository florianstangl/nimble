import Foundation
import IOKit
import IOKit.ps

/// Ein Messpunkt aller Systemwerte
struct StatsSnapshot {
    var cpu: Double = 0            // 0…1
    var gpu: Double? = nil         // 0…1, nil = nicht verfügbar
    var ramUsed: Double = 0        // Bytes
    var ramTotal: Double = 1
    var diskFree: Double = 0       // Bytes
    var diskTotal: Double = 1
    var battery: Double? = nil     // 0…1, nil = kein Akku (z. B. Mac mini)
    var charging = false
    var onAC = false
    var fans: [FanReading] = []    // leer = kein Lüfter (z. B. MacBook Air)

    var ram: Double { min(1, ramUsed / max(ramTotal, 1)) }
    var diskUsed: Double { min(1, 1 - diskFree / max(diskTotal, 1)) }
}

/// Misst CPU, GPU, RAM, freien Speicher, Akku und Lüfter – einmal pro Sekunde, solange jemand zuhört.
@MainActor
final class SystemStats {
    static let shared = SystemStats()

    private(set) var current = StatsSnapshot()
    private(set) var cpuHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var ramHistory: [Double] = []
    let historyLength = 90

    private var listeners: [UUID: @MainActor (StatsSnapshot) -> Void] = [:]
    private var timer: Timer?
    private var lastTicks: CPUTicks?
    private var tick = 0

    struct CPUTicks {
        var user: UInt64, system: UInt64, idle: UInt64, nice: UInt64
        var busy: UInt64 { user + system + nice }
        var total: UInt64 { busy + idle }
    }

    @discardableResult
    func subscribe(_ listener: @escaping @MainActor (StatsSnapshot) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = listener
        startIfNeeded()
        listener(current)
        return id
    }

    func unsubscribe(_ id: UUID) {
        listeners[id] = nil
        if listeners.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func startIfNeeded() {
        guard timer == nil else { return }
        sample()
        let t = Timer(timeInterval: 1.0, repeats: true) { _ in
            MainActor.assumeIsolated { SystemStats.shared.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func sample() {
        var s = current

        if let now = Self.readCPUTicks() {
            if let last = lastTicks, now.total > last.total {
                s.cpu = Double(now.busy - last.busy) / Double(now.total - last.total)
            }
            lastTicks = now
        }
        s.gpu = Self.gpuUsage()
        let mem = Self.memory()
        s.ramUsed = mem.used
        s.ramTotal = mem.total

        if tick % 10 == 0, let disk = Self.disk() {
            s.diskFree = disk.free
            s.diskTotal = disk.total
        }
        if tick % 5 == 0 {
            if let bat = Self.battery() {
                s.battery = bat.level
                s.charging = bat.charging
                s.onAC = bat.onAC
            } else {
                s.battery = nil
            }
        }
        if tick % 2 == 0 { s.fans = FanReader.shared.read() }
        tick += 1
        current = s

        func push(_ value: Double, _ list: inout [Double]) {
            list.append(value)
            if list.count > historyLength { list.removeFirst(list.count - historyLength) }
        }
        push(s.cpu, &cpuHistory)
        push(s.gpu ?? 0, &gpuHistory)
        push(s.ram, &ramHistory)

        for listener in listeners.values { listener(s) }
    }

    // MARK: - Messungen

    nonisolated static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(user: UInt64(info.cpu_ticks.0),
                        system: UInt64(info.cpu_ticks.1),
                        idle: UInt64(info.cpu_ticks.2),
                        nice: UInt64(info.cpu_ticks.3))
    }

    /// Belegter Arbeitsspeicher wie in der Aktivitätsanzeige: App-Speicher + fixiert + komprimiert
    nonisolated static func memory() -> (used: Double, total: Double) {
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, total) }
        let page = Double(getpagesize())
        let appMemory = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (max(appMemory, 0) + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        return (min(used, total), total)
    }

    /// GPU-Auslastung über IOKit (Apple-Silicon-GPU)
    nonisolated static func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var result: Double?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any],
               let util = perf["Device Utilization %"] as? NSNumber {
                result = max(result ?? 0, util.doubleValue / 100)
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return result.map { min(max($0, 0), 1) }
    }

    /// Bisher verbrauchte GPU-Zeit je App (Nanosekunden), aus den GPU-Clients im IORegistry.
    /// Die Differenz zwischen zwei Abfragen ergibt den Anteil an der GPU.
    nonisolated static func gpuClientTimes() -> [String: Double] {
        var result: [String: Double] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }
        var accelerator = IOIteratorNext(iterator)
        while accelerator != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                while child != 0 {
                    var properties: Unmanaged<CFMutableDictionary>?
                    if IORegistryEntryCreateCFProperties(child, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let dict = properties?.takeRetainedValue() as? [String: Any],
                       let creator = dict["IOUserClientCreator"] as? String,
                       let usage = dict["AppUsage"] as? [[String: Any]] {
                        // "pid 1234, WindowServer" → "WindowServer"
                        let parts = creator.components(separatedBy: ", ")
                        let name = parts.count > 1 ? parts.dropFirst().joined(separator: ", ") : creator
                        let total = usage.reduce(0.0) { sum, entry in
                            sum + ((entry["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0)
                        }
                        result[name, default: 0] += total
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(accelerator)
            accelerator = IOIteratorNext(iterator)
        }
        return result
    }

    nonisolated static func disk() -> (free: Double, total: Double)? {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return (Double(free), Double(total))
    }

    nonisolated static func battery() -> (level: Double, charging: Bool, onAC: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (desc["Type"] as? String) == "InternalBattery" else { continue }
            let current = (desc["Current Capacity"] as? NSNumber)?.doubleValue ?? 0
            let maximum = (desc["Max Capacity"] as? NSNumber)?.doubleValue ?? 100
            let charging = (desc["Is Charging"] as? Bool) ?? false
            let onAC = (desc["Power Source State"] as? String) == "AC Power"
            return (min(1, current / max(maximum, 1)), charging, onAC)
        }
        return nil
    }

    // MARK: - Formatierung

    nonisolated static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }

    nonisolated static func bytes(_ v: Double) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useGB, .useTB]
        return f.string(fromByteCount: Int64(v))
    }
}
