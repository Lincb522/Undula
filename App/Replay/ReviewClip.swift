import SwiftUI

struct ReviewClip: Identifiable {
    let id = UUID()
    let samples: [MachineSample]
    let title: String
    let partial: Bool
    let recent: Bool
    let markers: [Marker]
    let gaps: Int
    let start: Date
    let end: Date
    var duration: TimeInterval { end.timeIntervalSince(start) }

    struct Marker: Identifiable {
        let index: Int
        let signal: LoadSignal
        var id: Int { index }
    }

    init?(history: [MachineSample], from: Date, to: Date, title: String, recent: Bool = false) {
        guard to > from else { return nil }
        var rows = [MachineSample]()
        var signals = [Marker]()
        var breaks = 0
        var tracker = SignalTracker()
        for sample in history where sample.date >= from && sample.date <= to {
            if let last = rows.last {
                let dt = sample.date.timeIntervalSince(last.date)
                guard dt > 0 else { continue }
                if dt > 7.5 || sample.beginsSampling { breaks += 1 }
            }
            let old = tracker.current
            tracker.accept(sample)
            if let event = tracker.current, old != event || sample.beginsSampling {
                signals.append(Marker(index: rows.count, signal: event))
            }
            rows.append(sample)
        }
        guard let first = rows.first, let last = rows.last, first.date < last.date else { return nil }
        self.start = first.date
        self.end = last.date
        self.title = title
        self.recent = recent
        self.samples = rows
        self.gaps = breaks
        self.markers = signals
        self.partial =
            breaks > 0 || first.date.timeIntervalSince(from) > 7.5 || to.timeIntervalSince(last.date) > 7.5
    }

    func fraction(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(start) / duration))
    }

    /// A cursor always lands on a real sample, never on an interpolated point inside a sleep gap.
    func closest(_ x: Double) -> Int {
        let date = start.addingTimeInterval(min(1, max(0, x)) * duration)
        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].date < date { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return 0 }
        return date.timeIntervalSince(samples[low - 1].date) < samples[low].date.timeIntervalSince(date)
            ? low - 1 : low
    }

    func peak(_ metric: Metric) -> Int? {
        var best: (index: Int, value: Double)?
        for (i, s) in samples.enumerated() {
            if let n = metric.reading(s), n.isFinite, n > (best?.value ?? -.infinity) { best = (i, n) }
        }
        return best?.index
    }

    // Equal numbers of observations from either side, with no overlap or interpolation.
    // The pivot belongs to the second block. Do not cross sleep, pause, or a 60-second horizon.
    func pairedCount(at pivot: Int, in range: ClosedRange<Int>) -> Int {
        guard samples.indices.contains(range.lowerBound), samples.indices.contains(range.upperBound),
            range.contains(pivot), pivot > range.lowerBound, pivot < range.upperBound
        else { return 0 }
        let anchor = samples[pivot].date
        var count = 0
        for offset in 0..<min(pivot - range.lowerBound, range.upperBound - pivot + 1) {
            let i = pivot - offset - 1
            let j = pivot + offset
            if samples[i + 1].beginsSampling || samples[j].beginsSampling
                || samples[i + 1].date.timeIntervalSince(samples[i].date) > 7.5
                || samples[j].date.timeIntervalSince(samples[j - 1].date) > 7.5
                || anchor.timeIntervalSince(samples[i].date) > 60
                || samples[j].date.timeIntervalSince(anchor) > 60
            {
                break
            }
            count += 1
        }
        return count
    }

    func comparison(at pivot: Int, in range: ClosedRange<Int>) -> [PerformanceRecord]? {
        let n = pairedCount(at: pivot, in: range)
        guard n >= 2, var before = summary((pivot - n)...(pivot - 1)), var after = summary(pivot...(pivot + n - 1))
        else { return nil }
        before.label = "游标前"
        after.label = "从游标起"
        return [after, before]
    }

    func summary(_ selection: ClosedRange<Int>) -> PerformanceRecord? {
        guard selection.count >= 2, samples.indices.contains(selection.lowerBound),
            samples.indices.contains(selection.upperBound)
        else { return nil }
        let from = samples[selection.lowerBound].date
        let to = samples[selection.upperBound].date
        var record = PerformanceRecord(start: from, deadline: to, finish: to)
        record.label = recent ? "回看片段" : title
        var previous: Date?
        var continuous = false
        for var sample in samples[selection] {
            if let previous, sample.date.timeIntervalSince(previous) <= 7.5 && !sample.beginsSampling {
                continuous = true
            } else {
                sample.beginsSampling = true
            }
            record.add(sample)
            previous = sample.date
        }
        return continuous ? record : nil
    }
}

extension Monitor {
    var inspecting: Bool { clip != nil || comparing }

    func canReview(from: Date, to: Date) -> Bool {
        guard from < to, let last = history.last, last.date >= from, let first = history.first, first.date <= to
        else { return false }
        let cutoff = max(from, Date().addingTimeInterval(-900))
        guard let date = history.first(where: { $0.date >= cutoff })?.date, date < to else { return false }
        return history.contains { $0.date > date && $0.date <= to }
    }

    func review(from: Date, to: Date, title: String) {
        let now = Date()
        guard
            let value = ReviewClip(
                history: history.filter { $0.date >= now.addingTimeInterval(-900) },
                from: from, to: to, title: title)
        else { return }
        present(value)
    }

    func reviewRecent(_ seconds: Int = 900) {
        let now = Date()
        guard let end = latest?.date,
            let value = ReviewClip(
                history: history, from: max(now.addingTimeInterval(-900), end.addingTimeInterval(-Double(seconds))),
                to: end, title: "负载回看", recent: true)
        else { return }
        present(value)
    }

    func present(_ value: ReviewClip) {
        showRecord = false
        leaveWorkspace()
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) {
            presentation = .page
            quickPair = nil
            clip = value
        }
    }

    func compareRecords() {
        showRecord = false
        leaveWorkspace()
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) {
            presentation = .page
            clip = nil
            quickPair = nil
            comparisonID = UUID()
            comparing = true
        }
    }

    func dismissInspection() {
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) {
            if quickPair != nil { quickPair = nil } else if clip != nil { clip = nil } else { comparing = false }
        }
    }
}
