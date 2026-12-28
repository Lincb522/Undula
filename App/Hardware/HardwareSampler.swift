import Darwin
import Foundation
import IOKit

/// Percentages use 0...100. Rates and capacities use decimal MB/s and GB.
struct HardwareReading: Sendable {
    var gpuPercent: Double?
    var gpuName: String?
    var readMB: Double?
    var writeMB: Double?
    var diskTotalGB: Double?
    var diskAvailableGB: Double?
    var cores: [Double] = []
    var coreTypes: [String] = []
    var gpuCores: Int?
    var rendererPercent: Double?
    var tilerPercent: Double?

    var diskUsedGB: Double? {
        guard let total = diskTotalGB, let available = diskAvailableGB, total.isFinite, total > 0,
            (0...total).contains(available)
        else { return nil }
        return total - available
    }
}

/// IORegistry handles are owned exclusively by MonitoringEngine's actor. No user clients are opened.
private final class RegistryEntry {
    let handle: io_registry_entry_t
    init?(taking handle: io_registry_entry_t) {
        guard handle != IO_OBJECT_NULL else { return nil }
        self.handle = handle
    }
    deinit { IOObjectRelease(handle) }

    func property(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(handle, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

struct DriveBytes {
    let read: UInt64
    let write: UInt64
}

struct HardwareCounters {
    let time: TimeInterval
    let ticks: [CPUTicks]
    let drives: [UInt64: DriveBytes]

    func apply(since previous: Self?, to reading: inout HardwareReading) {
        guard let previous else { return }
        let seconds = time - previous.time
        guard seconds > 0, seconds <= 30 else { return }
        if ticks.count == previous.ticks.count {
            let loads = zip(ticks, previous.ticks).compactMap { $0.usage(since: $1)?.busy }
            // Do not shift CPU labels if a processor returned no ticks.
            if loads.count == ticks.count { reading.cores = loads }
        }
        guard !drives.isEmpty, drives.keys == previous.drives.keys else { return }
        var read = 0.0
        var write = 0.0
        for (id, current) in drives {
            guard let old = previous.drives[id], current.read >= old.read, current.write >= old.write else {
                return
            }
            read += Double(current.read - old.read)
            write += Double(current.write - old.write)
        }
        reading.readMB = read / seconds / 1_000_000
        reading.writeMB = write / seconds / 1_000_000
    }
}

struct HardwareSampler {
    private var previous: HardwareCounters?
    private var lastDiscovery: TimeInterval?
    private var accelerator: RegistryEntry?
    private var drives: [UInt64: RegistryEntry] = [:]
    private static let topology = readCoreTypes()

    mutating func sample(coreTicks ticks: [CPUTicks], uptime: TimeInterval, totalGB: Double?, availableGB: Double?)
        -> HardwareReading
    {
        // Only rediscover devices occasionally. Dropping the sampler closes all retained ports.
        if lastDiscovery.map({ uptime < $0 || uptime - $0 >= 60 }) ?? true {
            accelerator = RegistryEntry(
                taking: IOServiceGetMatchingService(
                    kIOMainPortDefault, IOServiceMatching("IOAccelerator")))
            drives = Self.internalDrives()
            lastDiscovery = uptime
        }
        var result = HardwareReading(diskTotalGB: totalGB, diskAvailableGB: availableGB)
        if ticks.count == Self.topology.count { result.coreTypes = Self.topology }
        let current = HardwareCounters(time: uptime, ticks: ticks, drives: readDrives())
        current.apply(since: previous, to: &result)
        previous = current
        if let accelerator {
            result.gpuName = accelerator.property("model") as? String
            if let count = accelerator.property("gpu-core-count") as? Int, count > 0 { result.gpuCores = count }
            if let stats = accelerator.property("PerformanceStatistics") as? [String: Any] {
                // Driver-specific metrics are optional. Do not infer device load from renderer/tiler data.
                result.gpuPercent = Self.percent(stats["Device Utilization %"])
                result.rendererPercent = Self.percent(stats["Renderer Utilization %"])
                result.tilerPercent = Self.percent(stats["Tiler Utilization %"])
            }
        }
        return result
    }

    static func percent(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            (0...100).contains(n.doubleValue)
        else { return nil }
        return n.doubleValue
    }

    static func coreTicks(_ host: host_t) -> [CPUTicks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var words: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &words) == KERN_SUCCESS,
            let info
        else { return [] }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(bitPattern: info),
                vm_size_t(words) * UInt(MemoryLayout<integer_t>.stride))
        }
        guard Int(words) == Int(count) * Int(CPU_STATE_MAX) else { return [] }
        return (0..<Int(count))
            .map { index in
                let base = index * Int(CPU_STATE_MAX)
                return CPUTicks(
                    user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                    system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                    idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                    nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            }
    }

    /// Index by CPU identifier, not by presumed E/P ordering or device model.
    private static func readCoreTypes() -> [String] {
        guard
            let root = RegistryEntry(
                taking: IORegistryEntryCopyFromPath(kIOMainPortDefault, "IODeviceTree:/cpus" as CFString))
        else { return [] }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root.handle, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var types: [Int: String] = [:]
        while let cpu = RegistryEntry(taking: IOIteratorNext(iterator)) {
            guard let id = cpu.property("logical-cpu-id") as? Int,
                let data = cpu.property("cluster-type") as? Data
            else { continue }
            let type = String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
            guard ["E", "P", "S"].contains(type), types[id] == nil else { return [] }
            types[id] = type
        }
        let ordered = (0..<types.count).compactMap { types[$0] }
        return ordered.count == types.count ? ordered : []
    }

    static func isInternalStorage(_ connection: [String: Any]) -> Bool {
        guard connection["Physical Interconnect Location"] as? String == "Internal",
            let type = connection["Physical Interconnect"] as? String
        else { return false }
        // SD card readers can report "Internal". Ignore them, disk images and USB devices.
        return ["Apple Fabric", "PCI-Express", "PCI", "SATA", "ATA", "SAS"].contains(type)
    }

    private static func internalDrives() -> [UInt64: RegistryEntry] {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
                == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(iterator) }
        var devices: [UInt64: RegistryEntry] = [:]
        while let entry = RegistryEntry(taking: IOIteratorNext(iterator)) {
            var parent: io_registry_entry_t = 0
            var id: UInt64 = 0
            guard IORegistryEntryGetParentEntry(entry.handle, kIOServicePlane, &parent) == KERN_SUCCESS,
                let provider = RegistryEntry(taking: parent),
                let connection = provider.property("Protocol Characteristics") as? [String: Any],
                isInternalStorage(connection), IORegistryEntryGetRegistryEntryID(entry.handle, &id) == KERN_SUCCESS
            else { continue }
            devices[id] = entry
        }
        return devices
    }

    private func readDrives() -> [UInt64: DriveBytes] {
        var bytes: [UInt64: DriveBytes] = [:]
        for (id, driver) in drives {
            guard let stats = driver.property("Statistics") as? [String: Any],
                let read = stats["Bytes (Read)"] as? UInt64, let write = stats["Bytes (Write)"] as? UInt64
            else { return [:] }
            bytes[id] = DriveBytes(read: read, write: write)
        }
        return bytes
    }
}
