import Darwin
import Foundation
import SystemConfiguration

struct MachineSample: Sendable {
    let date: Date
    let cpu: Double?
    let systemCPU: Double?
    let memoryGB: Double?
    let totalGB: Double
    let pressure: String
    let downMB: Double?
    let upMB: Double?
    let networkName: String
    let battery: Double?
    /// Battery discharge only, positive watts. Nil on AC and when the sensor is unavailable.
    let powerWatts: Double?
    let powerState: String
    let availableDiskGB: Double?
    let thermal: String

    var powerDetails = PowerReading()
    var memoryDetails: MemoryReading? = nil
    var hardware = HardwareReading()
    var sensors = SensorSummary()
    /// First sample after launch, wake or a period without monitoring.
    var loadHint: LoadHint?
    var beginsSampling = false
    var engine: EngineMetrics? = nil
    var hasBattery: Bool { battery != nil || powerDetails.hasBattery }
    var onBattery: Bool { powerDetails.onBattery }
    var isCharging: Bool { powerDetails.isCharging }
    var systemWatts: Double? { powerDetails.systemWatts }
}

actor MonitoringEngine {
    private var previousCPU: ProcessorFrame?
    private var lastCost: EngineCostSample?
    private var networkAt: TimeInterval?
    private var lastWallTime: Date?
    private var previousNetwork: NetworkCounters?
    private var previousTime: TimeInterval?
    private var lastDiskRead: TimeInterval?
    private var diskSpace: Double?
    private var diskCapacity: Double?
    private var hardwareSampler: HardwareSampler?
    private var sensorCache: (at: TimeInterval, value: SensorSummary)?
    private let totalBytes = ProcessInfo.processInfo.physicalMemory

    func reset() async {
        previousCPU = nil
        previousNetwork = nil
        previousTime = nil
        networkAt = nil
        lastWallTime = nil
        lastCost = nil
        lastDiskRead = nil
        sensorCache = nil
        hardwareSampler = nil
    }

    func sample(includeHardware: Bool = false, includeSensors: Bool = false) async -> MachineSample {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        let interval = uptime - (previousTime ?? uptime)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let cpu = ProcessorFrame.capture(host: host)
        let network = NetworkCounters.read()
        let netTime = ProcessInfo.processInfo.systemUptime
        let netInterval = netTime - (networkAt ?? netTime)
        let wall = lastWallTime.map { now.timeIntervalSince($0) } ?? 0
        let valid = (0.05...7.5).contains(interval) && abs(interval - wall) < 1 && wall > 0
        let usage = valid ? cpu.load(since: previousCPU) : nil
        let traffic = valid && (0.05...7.5).contains(netInterval)
            ? network?.rates(since: previousNetwork, seconds: netInterval) : nil
        let cost = EngineCostSample.read()
        let selfCPU = valid ? cost?.percent(since: lastCost) : nil
        lastCost = cost
        networkAt = netTime
        lastWallTime = now
        previousTime = uptime
        previousCPU = cpu
        previousNetwork = network

        if lastDiskRead.map({ uptime - $0 >= 30 }) ?? true {
            let volume = URL(filePath: "/", directoryHint: .isDirectory)
            let values = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            diskSpace = values?.volumeAvailableCapacity.flatMap { $0 >= 0 ? Double($0) / 1_000_000_000 : nil }
            diskCapacity = values?.volumeTotalCapacity.flatMap { $0 > 0 ? Double($0) / 1_000_000_000 : nil }
            lastDiskRead = uptime
        }

        var hardware = HardwareReading()
        if includeHardware {
            if !valid || hardwareSampler == nil { hardwareSampler = HardwareSampler() }
            hardware =
                hardwareSampler?
                .sample(
                    coreTicks: cpu.fallback ? [] : cpu.ticks, uptime: uptime, totalGB: diskCapacity, availableGB: diskSpace) ?? HardwareReading()
        } else {
            hardwareSampler = nil
        }
        if includeSensors && (sensorCache.map { uptime - $0.at >= 5 || uptime < $0.at } ?? true) {
            sensorCache = (uptime, SensorSummary.read())
        }
        let power = PowerReading.read(at: now)
        let memory = MemoryReading.read(host: host, totalBytes: totalBytes)
        return MachineSample(
            date: now, cpu: usage?.busy, systemCPU: usage?.system,
            memoryGB: memory.map { Double($0.usedBytes) / 1_073_741_824 },
            totalGB: Double(totalBytes) / 1_073_741_824, pressure: memoryPressure(),
            downMB: traffic?.down, upMB: traffic?.up, networkName: network?.name ?? "未连接",
            battery: power.percentage, powerWatts: power.dischargeWatts, powerState: power.state,
            availableDiskGB: diskSpace, thermal: thermalState(), powerDetails: power,
            memoryDetails: memory, hardware: hardware,
            sensors: includeSensors ? sensorCache?.value ?? SensorSummary() : SensorSummary(),
            beginsSampling: !valid,
            engine: EngineMetrics(seconds: valid ? interval : nil, cpu: selfCPU, footprint: cost?.footprint,
                cores: cpu.fallback ? 0 : cpu.ticks.count,
                acquisitionMS: (ProcessInfo.processInfo.systemUptime - uptime) * 1000, fallback: cpu.fallback)
        )
    }

    private func memoryPressure() -> String {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return "未知"
        }
        switch level {
        case 1: return "正常"
        case 2: return "警告"
        case 4: return "严重"
        default: return "未知"
        }
    }

    private func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "正常"
        case .fair: return "温热"
        case .serious: return "较热"
        case .critical: return "过热"
        @unknown default: return "未知"
        }
    }
}

struct CPUTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    static func read(_ host: host_t) -> Self? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return Self(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    func usage(since previous: Self?) -> (busy: Double, system: Double)? {
        guard let previous else { return nil }
        // Mach exposes wrapping 32-bit totals, summed across all cores.
        let kernel = Double(system &- previous.system)
        let busy = Double(user &- previous.user) + kernel + Double(nice &- previous.nice)
        let total = busy + Double(idle &- previous.idle)
        guard total > 0 else { return nil }
        return (busy * 100 / total, kernel * 100 / total)
    }
}

struct NetworkCounters {
    struct Bytes {
        let received: UInt64
        let sent: UInt64
        var index: UInt32? = nil
    }

    let interfaces: [String: Bytes]
    var name: String { interfaces.keys.sorted().joined(separator: " + ") }

    func rates(since previous: Self?, seconds: Double) -> (down: Double, up: Double)? {
        guard let previous, seconds.isFinite, seconds > 0, !interfaces.isEmpty, interfaces.keys == previous.interfaces.keys else { return nil }
        var down = 0.0
        var up = 0.0
        for (name, bytes) in interfaces {
            guard let last = previous.interfaces[name], bytes.index == last.index, bytes.received >= last.received, bytes.sent >= last.sent
            else {
                return nil
            }
            down += Double(bytes.received - last.received)
            up += Double(bytes.sent - last.sent)
        }
        return (down / seconds / 1_000_000, up / seconds / 1_000_000)
    }

    static func read() -> Self? {
        let targets = activeInterfaces()
        guard !targets.isEmpty else { return nil }
        // getifaddrs exposes 32-bit totals. Use the routing table's 64-bit counters
        // so that a long interval on a fast link won't wrap.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        let count = u_int(mib.count)
        var size = 0
        guard sysctl(&mib, count, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, count, &data, &size, nil, 0) == 0 else { return nil }
        var found = [String: Bytes]()
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset + 4 <= size {
                let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { break }
                defer { offset += length }
                guard buffer[offset + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard let name = targets[UInt32(message.ifm_index)] else { continue }
                let counters = message.ifm_data
                found[name] = Bytes(received: counters.ifi_ibytes, sent: counters.ifi_obytes, index: UInt32(message.ifm_index))
            }
        }
        return found.count == targets.count ? Self(interfaces: found) : nil
    }

    private static func activeInterfaces() -> [UInt32: String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(first) }
        var active = Set<String>()
        var current = head
        while let pointer = current {
            let item = pointer.pointee
            current = item.ifa_next
            let flags = Int32(bitPattern: item.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                let address = item.ifa_addr
            else { continue }
            let family = Int32(address.pointee.sa_family)
            if family == AF_INET || family == AF_INET6 { active.insert(String(cString: item.ifa_name)) }
        }

        // Wi-Fi, Ethernet and tethered interfaces are counted once, below VPN tunnels.
        // If only virtual interfaces have IP addresses, select the OS default route.
        var names = active.filter { $0.hasPrefix("en") && $0.dropFirst(2).allSatisfy(\.isNumber) }
        if names.isEmpty {
            for family in ["IPv4", "IPv6"] {
                let key = "State:/Network/Global/\(family)" as CFString
                if let route = SCDynamicStoreCopyValue(nil, key) as? [String: Any],
                    let name = route["PrimaryInterface"] as? String, active.contains(name)
                {
                    names.insert(name)
                    break
                }
            }
        }
        var result = [UInt32: String]()
        for name in names {
            let index = if_nametoindex(name)
            if index != 0 { result[index] = name }
        }
        return result
    }
}
