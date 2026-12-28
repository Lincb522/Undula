import Foundation

/// Only flags directly observed conditions. No diagnosis is inferred from coincident peaks.
enum LoadSignal: String, Sendable {
    case pressure = "内存有压力"
    case hot = "系统偏热"
    case low = "电量偏低"
    case busy = "CPU 持续高负载"

    func metric(for sample: MachineSample?) -> Metric {
        switch self {
        case .pressure: return .ram
        case .busy: return .cpu
        case .hot: return sample?.sensors.cpuMean == nil ? .cpu : .temperature
        case .low: return .power
        }
    }
}

/// Time-based rather than sample-count based so the policy works when monitoring slows down.
struct SignalTracker {
    private var elevatedSince: Date?
    private var last: Date?
    private(set) var current: LoadSignal?

    mutating func accept(_ sample: MachineSample) {
        let delta = last.map { sample.date.timeIntervalSince($0) }
        if sample.beginsSampling || delta == nil || (delta ?? 0) <= 0 || (delta ?? 0) > 7.5 {
            elevatedSince = nil
            current = nil
        }
        last = sample.date
        if let cpu = sample.cpu, cpu.isFinite, cpu >= (current == .busy ? 70 : 80) {
            if elevatedSince == nil { elevatedSince = sample.date }
        } else {
            elevatedSince = nil
        }
        if sample.pressure == "严重" || sample.pressure == "警告" {
            current = .pressure
        } else if ["过热", "较热"].contains(sample.thermal) {
            current = .hot
        } else if sample.onBattery, let battery = sample.battery, (0...15).contains(battery) {
            current = .low
        } else if let elevatedSince, sample.date.timeIntervalSince(elevatedSince) >= 8 {
            current = .busy
        } else {
            current = nil
        }
    }
}

/// One recent process reading, retained in memory only, separate from persisted summaries.
struct LoadHint: Equatable, Sendable {
    let name: String
    let cpu: Double
    let sampledAt: Date
    static func busiest(in tasks: [RunningTask], at date: Date) -> Self? {
        guard
            let top = tasks.lazy.filter({ $0.uid == getuid() && ($0.cpu ?? 0) >= 1 && $0.cpu?.isFinite == true })
                .max(by: { ($0.cpu ?? 0) < ($1.cpu ?? 0) }), let cpu = top.cpu
        else { return nil }
        return Self(name: top.name, cpu: cpu, sampledAt: date)
    }
}
