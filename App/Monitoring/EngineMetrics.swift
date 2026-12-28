import Darwin
import Foundation

/// One process CPU clock, independent of the system's core count.
/// getrusage times are in seconds + microseconds, not Mach absolute ticks.
struct EngineCostSample {
    let uptime: Double
    let cpuSeconds: Double
    let footprint: UInt64?
    static func read() -> Self? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let elapsed = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        return Self(uptime: ProcessInfo.processInfo.systemUptime, cpuSeconds: elapsed,
                    footprint: MemoryApplications.footprint(of: getpid()))
    }
    func percent(since last: Self?) -> Double? {
        guard let last else { return nil }
        let dt = uptime - last.uptime
        let consumed = cpuSeconds - last.cpuSeconds
        guard (0.05...7.5).contains(dt), consumed.isFinite, consumed >= 0 else { return nil }
        return consumed * 100 / dt
    }
}

struct EngineMetrics: Sendable {
    let seconds: Double?
    let cpu: Double?
    let footprint: UInt64?
    let cores: Int
    let acquisitionMS: Double
    let fallback: Bool
}

/// Sum deltas before dividing, so a CPU reporting fewer ticks gets its actual weight.
/// Never splice a new processor layout or an aggregate counter into a per-core interval.
struct ProcessorFrame {
    let ticks: [CPUTicks]
    let fallback: Bool
    static func capture(host: host_t) -> Self {
        let cores = HardwareSampler.coreTicks(host)
        if !cores.isEmpty { return Self(ticks: cores, fallback: false) }
        return Self(ticks: CPUTicks.read(host).map { [$0] } ?? [], fallback: true)
    }
    func load(since previous: Self?) -> (busy: Double, system: Double)? {
        guard let previous, !ticks.isEmpty, previous.fallback == fallback,
              ticks.count == previous.ticks.count else { return nil }
        var busy = 0.0, kernel = 0.0, total = 0.0
        for (new, old) in zip(ticks, previous.ticks) {
            let k = Double(new.system &- old.system)
            let b = Double(new.user &- old.user) + k + Double(new.nice &- old.nice)
            let t = b + Double(new.idle &- old.idle)
            // A backwards reset gives a near-UInt32.max delta. A real wrap gives a small one.
            guard t < Double(UInt32.max) / 2 else { return nil }
            kernel += k
            busy += b
            total += t
        }
        guard total > 0 else { return nil }
        return (busy * 100 / total, kernel * 100 / total)
    }
}
