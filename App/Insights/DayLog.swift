import Foundation
import Observation

// Only numeric telemetry goes to disk. No names, networks, paths, input or process identifiers.
struct DayPoint: Codable, Equatable, Sendable {
    let date: Date
    var cpu: Double?
    var memoryGB: Double?
    var battery: Double?
    var onBattery = false
    var beginsSampling = false
    var powerWatts: Double?
    var systemWatts: Double?
    var downMB: Double?
    var upMB: Double?
    var warning = 0

    var alertName: String? {
        switch warning {
        case 1: "CPU 高负载"
        case 2: "内存压力"
        case 3: "系统偏热"
        default: nil
        }
    }

    func follows(_ prior: Self) -> Bool {
        let dt = date.timeIntervalSince(prior.date)
        return !beginsSampling && dt > 0 && dt <= 7.5
    }
}

extension DayPoint {
    init(_ sample: MachineSample, signal: LoadSignal?) {
        self.init(date: sample.date, cpu: sample.cpu, memoryGB: sample.memoryGB, battery: sample.battery,
                  onBattery: sample.onBattery, beginsSampling: sample.beginsSampling,
                  powerWatts: sample.powerWatts, systemWatts: sample.systemWatts,
                  downMB: sample.downMB, upMB: sample.upMB)
        switch signal {
        case .busy: warning = 1
        case .pressure: warning = 2
        case .hot: warning = 3
        default: break
        }
    }
}

@MainActor @Observable final class DayLog {
    private(set) var enabled = true
    private(set) var revision = 0
    private(set) var loading = false
    private(set) var storageIssue = false
    @ObservationIgnored private(set) var points: [DayPoint] = []
    @ObservationIgnored private var pending: [DayPoint] = []
    @ObservationIgnored private var lastChange: Date?
    private(set) var generation = 0
    @ObservationIgnored private var archive: DayArchive?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var nextIsStart = true
    private let key = "history.day.enabled"

    // The application delegate alone enables disk access. Previews and test monitors stay in memory.
    func connect(_ archive: DayArchive, defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        self.archive = archive
        enabled = defaults.object(forKey: key) as? Bool ?? true
        guard enabled else { archive.clear(); storageIssue = archive.hasError; return }
        loading = true
        let token = generation
        archive.read(now: now) { [weak self] past in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.enabled else { return }
                self.loading = false
                self.storageIssue = archive.hasError
                let boundary = self.points.first?.date ?? .distantFuture
                let cutoff = (self.points.last?.date ?? now).addingTimeInterval(-86400)
                self.points = past.filter { $0.date >= cutoff && $0.date < boundary } + self.points
                self.revision &+= 1
            }
        }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults?.set(value, forKey: key)
        if !value { clear() }
    }

    func clear() {
        generation &+= 1
        loading = false
        points.removeAll()
        pending.removeAll()
        lastChange = nil
        nextIsStart = true
        archive?.clear()
        storageIssue = archive?.hasError ?? false
        revision &+= 1
    }

    func add(_ input: DayPoint) {
        guard enabled else { return }
        var point = input
        let now = point.date
        if let last = points.last, now <= last.date {
            if now == last.date { return }
            // A backward clock adjustment must never connect a new run to future data.
            generation &+= 1
            loading = false
            points.removeAll { $0.date >= now }
            pending.removeAll { $0.date >= now }
            lastChange = nil
            nextIsStart = true
        }
        if nextIsStart || points.last.map({ !point.follows($0) }) == true { point.beginsSampling = true }
        nextIsStart = false
        points.append(point)
        if archive != nil {
            pending.append(point)
            if let start = pending.first, now.timeIntervalSince(start.date) >= 59 || pending.count >= 120 {
                persist()
            }
        }
        // Never invalidate the dashboard for every appended sample. Refresh open insights in batches.
        let cadence: TimeInterval = points.count < 30 ? 2 : 15
        if point.beginsSampling || points.count == 2 || now.timeIntervalSince(lastChange ?? .distantPast) >= cadence {
            let cutoff = now.addingTimeInterval(-86400)
            if let first = points.first, first.date < cutoff {
                points.removeFirst(points.prefix(while: { $0.date < cutoff }).count)
            }
            lastChange = now
            revision &+= 1
        }
    }

    private func persist() {
        guard !pending.isEmpty, let archive else { return }
        let token = generation
        archive.append(pending) { [weak self] failed in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                if self.storageIssue != failed { self.storageIssue = failed }
            }
        }
        pending.removeAll(keepingCapacity: true)
    }

    func pause(exiting: Bool = false) {
        nextIsStart = true
        persist()
        if exiting { archive?.flush() }
    }
}
