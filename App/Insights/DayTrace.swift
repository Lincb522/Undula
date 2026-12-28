import Foundation

/// Columns only serve drawing. Cursor readings and peaks always come from individual observations.
struct DayTrace {
    struct Column {
        let offset: Double
        var high: Double
        var low: Double
        let connected: Bool
    }
    struct Series {
        var columns: [Column] = []
        var peak: DayPoint?
        var highest: Double = 0
        var minimum: Double = .infinity
        private var previousBin = -1
        private var available = false
        mutating func add(_ value: Double?, _ point: DayPoint, _ fraction: Double, _ continuous: Bool) {
            guard let value, value.isFinite, value >= 0 else { available = false; return }
            if value > highest || peak == nil { peak = point; highest = value }
            minimum = min(minimum, value)
            let bin = Int(fraction * 650)
            if continuous && available && bin == previousBin {
                let i = columns.count - 1
                if columns[i].high < value { columns[i].high = value }
                if columns[i].low > value { columns[i].low = value }
            } else {
                columns.append(Column(offset: fraction, high: value, low: value, connected: continuous && available))
            }
            available = true
            previousBin = bin
        }
    }
    let range: ClosedRange<Date>
    var cpu = Series(), ram = Series(), network = Series(), battery = Series()
    var events: [DayPoint] = []
    var seconds: TimeInterval = 0
    var latest: DayPoint?
    var first: DayPoint?
    var duration: Double { max(0.001, range.upperBound.timeIntervalSince(range.lowerBound)) }

    init?(_ points: [DayPoint], range requested: ClosedRange<Date>? = nil,
          span: TimeInterval = 86400, upload: Bool = false) {
        guard let oldest = points.first, let newest = points.last else { return nil }
        let cutoff = newest.date.addingTimeInterval(-min(max(1, span), 86400))
        range = requested ?? max(cutoff, oldest.date)...newest.date
        let start = Self.index(of: range.lowerBound, in: points)
        let length = max(0.001, range.upperBound.timeIntervalSince(range.lowerBound))
        for sample in points.dropFirst(start) {
            if sample.date > range.upperBound { break }
            let x = sample.date.timeIntervalSince(range.lowerBound) / length
            let linked = latest.map { sample.follows($0) } ?? false
            if linked, let latest { seconds += sample.date.timeIntervalSince(latest.date) }
            if sample.alertName != nil, !linked || latest?.warning != sample.warning {
                events.append(sample)
            }
            cpu.add(sample.cpu, sample, x, linked)
            ram.add(sample.memoryGB, sample, x, linked)
            network.add(upload ? sample.upMB : sample.downMB, sample, x, linked)
            battery.add(sample.battery, sample, x, linked)
            if first == nil { first = sample }
            latest = sample
        }
        if latest == nil { return nil }
    }

    private static func index(of date: Date, in points: [DayPoint]) -> Int {
        var l = 0, r = points.count
        while l < r {
            let m = l + (r - l) / 2
            if points[m].date < date { l = m + 1 } else { r = m }
        }
        return l
    }

    func fraction(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(range.lowerBound) / duration))
    }

    /// Do not snap a cursor inside a sleep gap to an unrelated peak.
    func reading(_ date: Date, points: [DayPoint]) -> DayPoint? {
        guard range.contains(date), let first, let latest, first.date <= date, latest.date >= date else { return nil }
        let i = Self.index(of: date, in: points)
        guard i < points.count else { return nil }
        let right = points[i]
        if right.date == date { return right }
        guard i > 0, right.follows(points[i - 1]) else { return nil }
        return right.date.timeIntervalSince(date) < date.timeIntervalSince(points[i - 1].date) ? right : points[i - 1]
    }
}
