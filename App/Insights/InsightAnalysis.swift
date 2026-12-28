import Foundation

struct RestHistory {
    struct Session: Identifiable {
        let id = UUID()
        let start: Date
        let end: Date
        let from: Double
        let to: Double
        var hint: String?
        var drop: Double { from - to }
        var duration: Double { end.timeIntervalSince(start) }
        var hourly: Double? { duration >= 1800 && drop >= 0 ? drop * 3600 / duration : nil }
        var flagged: Bool { drop >= 3 && (hourly ?? 0) >= 2 }
    }
    private var pending: (date: Date, level: Double, hint: String?)?
    private(set) var sessions: [Session] = []
    mutating func begin(at date: Date, power: PowerReading, hint: LoadHint?) {
        pending = nil
        guard power.onBattery, let level = power.percentage, (0...100).contains(level) else { return }
        let recent = hint.flatMap { (0...7.5).contains(date.timeIntervalSince($0.sampledAt)) ? $0.name : nil }
        pending = (date, level, recent)
    }
    mutating func end(at date: Date, power: PowerReading) {
        defer { pending = nil }
        guard let pending, date.timeIntervalSince(pending.date) >= 60, power.onBattery,
              let after = power.percentage, (0...100).contains(after), after <= pending.level else { return }
        sessions.insert(Session(start: pending.date, end: date, from: pending.level, to: after, hint: pending.hint), at: 0)
        if sessions.count > 12 { sessions.removeLast() }
    }
    mutating func forgetNames() {
        pending?.hint = nil
        for i in sessions.indices { sessions[i].hint = nil }
    }
}

struct LoadEvent: Identifiable {
    let id: Date
    let reason: LoadSignal
    let peak: Double?
    let maxMemory: Double?
    let disk: Double?
    let hint: String?
    let start: Date
    let end: Date
    let trace: [Double?]

    /// Each time slice comes from a single continuous run. An event never looks back across sleep.
    static func recent(_ history: [MachineSample]) -> [Self] {
        guard let end = history.last?.date else { return [] }
        let samples = history.filter { $0.date >= end.addingTimeInterval(-900) }
        var tracker = SignalTracker()
        var markers: [(Int, LoadSignal)] = []
        var previous: Date?
        for (index, sample) in samples.enumerated() {
            if let previous, sample.beginsSampling || !(0...7.5).contains(sample.date.timeIntervalSince(previous)) {
                tracker = SignalTracker()
            }
            previous = sample.date
            let old = tracker.current
            tracker.accept(sample)
            if let reason = tracker.current, reason != old, reason != .low {
                markers.append((index, reason))
            }
        }
        return markers.suffix(10).reversed().map { index, reason in
            let event = samples[index].date
            var left = index, right = index
            func continuous(_ i: Int) -> Bool {
                !samples[i].beginsSampling && (0...7.5).contains(samples[i].date.timeIntervalSince(samples[i-1].date))
            }
            while left > 0 && continuous(left) && event.timeIntervalSince(samples[left-1].date) <= 30 { left -= 1 }
            while right + 1 < samples.count && continuous(right+1) && samples[right+1].date.timeIntervalSince(event) <= 30 { right += 1 }
            let rows = samples[left...right]
            let near = rows.compactMap(\.loadHint)
                .filter { abs($0.sampledAt.timeIntervalSince(event)) <= 4 && $0.sampledAt >= samples[left].date }
                .max { $0.cpu < $1.cpu }
            return Self(id: event, reason: reason, peak: rows.compactMap(\.cpu).max(),
                        maxMemory: rows.compactMap(\.memoryGB).max(),
                        disk: rows.compactMap { $0.hardware.writeMB }.max(), hint: near?.name,
                        start: samples[left].date, end: samples[right].date, trace: rows.map(\.cpu))
        }
    }
}

private protocol BuildSample {
    var date: Date { get }
    var cpu: Double? { get }
    var memoryGB: Double? { get }
    var systemWatts: Double? { get }
    var beginsSampling: Bool { get }
}

extension MachineSample: BuildSample {}
extension DayPoint: BuildSample {}

/// A build intersects whole-Mac telemetry. Never add two overlapping sources together.
struct BuildWindow: Identifiable {
    let record: BuildRecord
    var id: URL { record.id }
    private(set) var peakCPU: Double?
    private(set) var peakMemory: Double?
    private(set) var wattHours: Double?
    private(set) var coverage = 0.0
    private(set) var fromDay = false

    init(_ record: BuildRecord, history: [MachineSample]) {
        self.init(record, samples: history)
    }

    init(_ record: BuildRecord, points: [DayPoint], history: [MachineSample]) {
        var day = Self(record, samples: points)
        day.fromDay = true
        // The fifteen-minute buffer can predate enabling or clearing day storage.
        if day.coverage < 1, let range = record.timeRange, let first = history.first,
           first.date < range.upperBound {
            let recent = Self(record, history: history)
            if recent.coverage > day.coverage {
                self = recent
                return
            }
        }
        self = day
    }

    static func canReview(_ record: BuildRecord, points: [DayPoint]) -> Bool {
        guard let range = record.timeRange else { return false }
        let first = lowerBound(range.lowerBound, in: points)
        var index = first + 1
        while index < points.count && points[index].date <= range.upperBound {
            if points[index].follows(points[index - 1]) { return true }
            index += 1
        }
        return false
    }

    // Both streams are in chronological order. A short build should not scan an entire day.
    private static func lowerBound<S: BuildSample>(_ start: Date, in rows: [S]) -> Int {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if rows[mid].date < start { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private init<S: BuildSample>(_ record: BuildRecord, samples: [S]) {
        self.record = record
        guard let range = record.timeRange, let seconds = record.duration,
              samples.count >= 2, samples[0].date < range.upperBound else { return }
        var energy = 0.0, powerDuration = 0.0, observed = 0.0
        let first = max(1, Self.lowerBound(range.lowerBound, in: samples))
        for i in first..<samples.count {
            let a = samples[i - 1], b = samples[i]
            if a.date >= range.upperBound { break }
            let dt = b.date.timeIntervalSince(a.date)
            guard !b.beginsSampling, dt > 0, dt <= 7.5 else { continue }
            let t = min(b.date, range.upperBound).timeIntervalSince(max(a.date, range.lowerBound))
            guard t > 0 else { continue }
            observed += t
            if range.contains(b.date) {
                if let value = b.cpu, (0...100).contains(value) { peakCPU = max(value, peakCPU ?? 0) }
                if let value = b.memoryGB, value.isFinite, value >= 0 { peakMemory = max(value, peakMemory ?? 0) }
            }
            if let watts = a.systemWatts, watts.isFinite, watts > 0,
               let end = b.systemWatts, end.isFinite, end > 0 {
                energy += watts * t
                powerDuration += t
            }
        }
        let tolerance = min(0.00001, seconds / 1000)
        coverage = observed >= seconds - tolerance ? 1 : observed / seconds
        if powerDuration >= seconds - tolerance, energy.isFinite { wattHours = energy / 3600 }
    }
}
