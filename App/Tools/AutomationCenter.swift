import Foundation
import Observation

enum RuleMetric: String, Codable, CaseIterable, Sendable {
    case cpu, memory, download, upload, battery, watts, disk, write

    private var metric: Metric {
        switch self {
        case .cpu: .cpu
        case .memory: .ram
        case .download: .net
        case .upload: .upload
        case .battery: .power
        case .watts: .watts
        case .disk: .disk
        case .write: .write
        }
    }

    var title: String {
        switch self {
        case .cpu: "CPU 占用"
        case .memory: "已用内存"
        case .download: "下载速度"
        case .upload: "上传速度"
        case .battery: "电池电量"
        case .watts: "整机功率"
        case .disk: "可用空间"
        case .write: "磁盘写入"
        }
    }

    var symbol: String { metric.symbol }
    var unit: String { metric.unit }
    var limits: ClosedRange<Double> {
        switch self {
        case .cpu, .battery: 0...100
        case .memory: 0...2048
        case .download, .upload, .write: 0...100_000
        case .watts: 0...2000
        case .disk: 0...128_000
        }
    }

    var suggested: Double {
        switch self {
        case .cpu: 80
        case .memory: 16
        case .download: 30
        case .upload: 10
        case .battery, .disk: 20
        case .watts: 40
        case .write: 100
        }
    }

    func value(_ sample: MachineSample) -> Double? {
        validated(metric.reading(sample))
    }

    fileprivate func archivedValue(_ point: DayPoint) -> Double? {
        switch self {
        case .cpu: validated(point.cpu)
        case .memory: validated(point.memoryGB)
        case .download: validated(point.downMB)
        case .upload: validated(point.upMB)
        case .battery: validated(point.battery)
        case .watts: validated(point.systemWatts)
        case .disk, .write: nil
        }
    }

    private func validated(_ reading: Double?) -> Double? {
        guard let reading, reading.isFinite, reading >= 0 else { return nil }
        if (self == .cpu || self == .battery) && reading > 100 { return nil }
        return reading
    }
}

enum RuleAction: String, Codable, CaseIterable, Sendable {
    case notify, timeline, tasks, power, writes

    var title: String {
        switch self {
        case .notify: "弹出提醒"
        case .timeline: "打开时间轴"
        case .tasks: "打开任务管理"
        case .power: "打开耗电页"
        case .writes: "开始写入追踪"
        }
    }

    var symbol: String {
        switch self {
        case .notify: "bell"
        case .timeline: "clock.arrow.circlepath"
        case .tasks: "list.bullet.rectangle"
        case .power: "bolt"
        case .writes: "internaldrive"
        }
    }
}

struct AutomationRule: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var metric: RuleMetric
    var above: Bool
    var threshold: Double
    var hold: Int
    var cooldown: Int
    var action: RuleAction
    var enabled = false

    static let holds = [0, 5, 15, 30, 60, 120, 300]
    static let cooldowns = [0, 60, 300, 900, 1800, 3600]

    fileprivate var valid: Bool {
        metric.limits.contains(threshold) && threshold.isFinite
            && Self.holds.contains(hold) && Self.cooldowns.contains(cooldown)
    }

    fileprivate func matches(_ value: Double) -> Bool {
        above ? value >= threshold : value <= threshold
    }

    /// Only applied after a fire. A pending hold always requires a continuous match.
    fileprivate func recovered(_ value: Double) -> Bool {
        let margin = metric == .cpu || metric == .battery ? 0.5 : min(0.5, threshold * 0.01)
        if above { return value < threshold && value <= max(0, threshold - margin) }
        let upper = metric == .cpu || metric == .battery ? 100.0 : Double.infinity
        return value > threshold && value >= min(upper, threshold + margin)
    }
}

struct RuleFire: Identifiable, Sendable {
    let id: UUID
    let date: Date
    let rule: AutomationRule
    let value: Double

    init(id: UUID = UUID(), date: Date, rule: AutomationRule, value: Double) {
        self.id = id
        self.date = date
        self.rule = rule
        self.value = value
    }
}

struct RuleBacktest: Sendable {
    let count: Int
    let last: Date?
    let readings: Int
}

/// Evaluates the monitor's existing sample stream. No extra timers or work when all rules are off.
@MainActor @Observable final class AutomationCenter {
    private struct Configuration: Codable {
        let rules: [AutomationRule]
        let paused: Bool
    }

    private struct State: Equatable {
        var since: Date?
        var latched = false
        var until: Date?

        mutating func evaluate(_ rule: AutomationRule, date: Date, reading: Double?,
                               interval: TimeInterval?, beginsSampling: Bool) -> Double? {
            if beginsSampling || interval.map({ $0 <= 0 || $0 > 7.5 }) == true { since = nil }
            if let interval, interval < 0, let until {
                // Preserve remaining cooldown instead of waiting for wall time to catch up.
                self.until = until.addingTimeInterval(interval)
            }
            if let until, date >= until { self.until = nil }
            guard let reading else {
                // A missing sensor breaks a hold, but isn't evidence of recovery.
                since = nil
                return nil
            }
            if latched && rule.recovered(reading) { latched = false }
            guard !latched, until == nil, rule.matches(reading) else {
                since = nil
                return nil
            }
            let start = since ?? date
            guard date.timeIntervalSince(start) >= Double(rule.hold) else {
                since = start
                return nil
            }
            since = nil
            latched = true
            if rule.cooldown > 0 { until = date.addingTimeInterval(Double(rule.cooldown)) }
            return reading
        }
    }

    static let limit = 24
    private static let storageKey = "automation.rules.v1"
    private(set) var rules: [AutomationRule] = []
    var paused = false {
        didSet {
            guard paused != oldValue else { return }
            resetContinuity()
            persist()
        }
    }

    var needsSamples: Bool { !paused && rules.contains(where: \.enabled) }
    var needsHardware: Bool { !paused && rules.contains { $0.enabled && $0.metric == .write } }

    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var states: [UUID: State] = [:]
    @ObservationIgnored private var previousDate: Date?
    private var progressValues: [UUID: Double] = [:]

    func connect(_ defaults: UserDefaults) {
        self.defaults = nil
        states.removeAll()
        previousDate = nil
        progressValues.removeAll()
        let configuration = defaults.data(forKey: Self.storageKey).flatMap {
            try? JSONDecoder().decode(Configuration.self, from: $0)
        }
        var seen = Set<UUID>()
        let unique = (configuration?.rules ?? []).filter { $0.valid && seen.insert($0.id).inserted }
        rules = Array(unique.prefix(Self.limit))
        paused = configuration?.paused ?? false
        self.defaults = defaults
    }

    private func persist() {
        guard let defaults,
              let data = try? JSONEncoder().encode(Configuration(rules: rules, paused: paused)) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    @discardableResult
    func save(_ rule: AutomationRule) -> Bool {
        guard rule.valid else { return false }
        if let i = rules.firstIndex(where: { $0.id == rule.id }) {
            guard rules[i] != rule else { return true }
            rules[i] = rule
        } else {
            guard rules.count < Self.limit else { return false }
            rules.append(rule)
        }
        states[rule.id] = nil
        progressValues[rule.id] = nil
        persist()
        return true
    }

    func remove(_ id: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules.remove(at: index)
        if rules.isEmpty { paused = false }
        states[id] = nil
        progressValues[id] = nil
        persist()
    }

    /// Sleep, interruption and pause invalidate elapsed holds. An already fired rule
    /// stays latched until a valid reading shows that the condition has cleared.
    func resetContinuity() {
        for rule in rules where states[rule.id]?.since != nil { states[rule.id]?.since = nil }
        if !progressValues.isEmpty { progressValues.removeAll(keepingCapacity: true) }
    }

    func progress(_ id: UUID) -> Double? { progressValues[id] }

    func accept(_ sample: MachineSample) -> [RuleFire] {
        guard needsSamples else { return [] }
        let date = sample.date
        guard date.timeIntervalSinceReferenceDate.isFinite else { resetContinuity(); return [] }
        let interval = previousDate.map { date.timeIntervalSince($0) }
        previousDate = date
        var fired: [RuleFire] = []
        for rule in rules where rule.enabled {
            let old = states[rule.id] ?? State()
            var state = old
            if let value = state.evaluate(rule, date: date, reading: rule.metric.value(sample),
                                          interval: interval, beginsSampling: sample.beginsSampling) {
                fired.append(RuleFire(date: date, rule: rule, value: value))
            }
            if state != old { states[rule.id] = state }
            let fraction = state.since.map { date.timeIntervalSince($0) / Double(max(rule.hold, 1)) }
            if progressValues[rule.id] != fraction { progressValues[rule.id] = fraction }
        }
        return fired
    }

    /// Replay a draft against available readings without arming rules, producing events,
    /// accessing defaults, mutating live holds or retaining any history.
    nonisolated static func backtest(_ rule: AutomationRule, points: [DayPoint]) -> RuleBacktest? {
        guard rule.metric != .disk, rule.metric != .write, rule.valid else { return nil }
        var state = State()
        var previous: Date?
        var count = 0, readings = 0
        var last: Date?
        for (i, point) in points.enumerated() {
            if i.isMultiple(of: 256) && Task.isCancelled { return nil }
            let date = point.date
            guard date.timeIntervalSinceReferenceDate.isFinite else { state.since = nil; continue }
            let reading = rule.metric.archivedValue(point)
            if reading != nil { readings += 1 }
            let interval = previous.map { date.timeIntervalSince($0) }
            if state.evaluate(rule, date: date, reading: reading,
                              interval: interval, beginsSampling: point.beginsSampling) != nil {
                count += 1
                last = date
            }
            previous = date
        }
        guard !Task.isCancelled else { return nil }
        return RuleBacktest(count: count, last: last, readings: readings)
    }
}
