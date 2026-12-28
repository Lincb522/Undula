import Foundation
import Observation

/// A start is evidence of charging, never merely the presence of a charger.
struct ChargeSession: Codable, Identifiable, Equatable, Sendable {
    enum Finish: String, Codable, Sendable {
        case live, target, full, unplugged, stopped, interrupted, imported
    }

    struct Point: Codable, Equatable, Sendable {
        let date: Date
        let percent: Int
        let charging: Bool
        let watts: Double?
        var gap = false
    }

    let id: UUID
    let start: Date
    let startPercent: Int
    var target: Int
    var points: [Point]
    var adapterWatts: Int?
    var peakWatts: Double?
    var chargingSeconds: TimeInterval = 0
    var measuredSeconds: TimeInterval = 0
    var wattSeconds = 0.0
    var finish = Finish.live
    var stoppedAt: Date?
    var end: Date { points.last?.date ?? start }
    var endPercent: Int { points.last?.percent ?? startPercent }
    var gain: Int { endPercent - startPercent }
    var averageWatts: Double? { measuredSeconds > 0 ? wattSeconds / measuredSeconds : nil }
    var isImported: Bool { finish == .imported }
    var isCharging: Bool { finish == .live && points.last?.charging == true }
    var hasGap: Bool { points.contains(where: \.gap) }

    init(first: Point, target: Int, adapter: Int?) {
        id = UUID()
        start = first.date
        startPercent = first.percent
        self.target = target
        points = [first]
        peakWatts = first.watts
        adapterWatts = adapter
    }

    init(archive: ChargeArchive.Entry, target: Int) {
        self.init(first: Point(date: archive.start, percent: archive.startPercent, charging: false, watts: nil),
                  target: target, adapter: nil)
        points.append(Point(date: archive.end, percent: archive.endPercent, charging: false, watts: nil, gap: true))
        finish = .imported
    }

    mutating func add(_ point: Point, adapter: Int?) {
        guard let previous = points.last else { return }
        let dt = point.date.timeIntervalSince(previous.date)
        // Do not integrate a gap or a transition. Neither end tells us exactly
        // when the battery stopped taking current.
        if !point.gap, dt > 0, previous.charging, point.charging {
            chargingSeconds += dt
            if let power = previous.watts, point.watts != nil {
                measuredSeconds += dt
                wattSeconds += power * dt
            }
        }
        if point.charging {
            if let value = point.watts { peakWatts = max(peakWatts ?? 0, value) }
            stoppedAt = nil
        } else if stoppedAt == nil { stoppedAt = point.date }
        if let adapter { adapterWatts = adapter }
        // Keep the leading edge of each step, and update just the trailing
        // sample. Statistics above still include all the high-frequency readings.
        if points.count >= 2, !point.gap, !previous.gap,
           previous.charging == point.charging, previous.percent == point.percent {
            let prior = points[points.count - 2]
            if prior.charging == point.charging, prior.percent == point.percent,
               point.date.timeIntervalSince(prior.date) < 90 {
                points.removeLast()
            }
        }
        points.append(point)
        if points.count > 192 {
            var compact = [points[0]]
            for index in stride(from: 2, to: points.count - 1, by: 2) {
                var retained = points[index]
                retained.gap = retained.gap || points[index - 1].gap
                compact.append(retained)
            }
            var last = point
            last.gap = last.gap || previous.gap
            compact.append(last)
            points = compact
        }
    }
}

@MainActor @Observable final class ChargeJournal {
    static let targets = [80, 85, 90, 95, 100]
    private enum Key {
        static let saved = "battery.charges.v1"
        static let live = "battery.active.v1"
        static let enabled = "battery.logging"
        static let target = "battery.target"
    }
    private(set) var current: ChargeSession?
    private(set) var history: [ChargeSession]
    private(set) var enabled: Bool
    private(set) var targetPercent: Int
    private(set) var importing = false
    private(set) var notice: String?
    private let defaults: UserDefaults
    @ObservationIgnored private var checkpoint: Date?
    @ObservationIgnored private var interrupted = true
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private var importTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        let limit = defaults.integer(forKey: Key.target)
        targetPercent = Self.targets.contains(limit) ? limit : 80
        let decoder = JSONDecoder()
        history = defaults.data(forKey: Key.saved)
            .flatMap { try? decoder.decode([ChargeSession].self, from: $0) }?
            .filter { !$0.points.isEmpty && $0.finish != .live } ?? []
        if enabled, let data = defaults.data(forKey: Key.live),
           let pending = try? decoder.decode(ChargeSession.self, from: data),
           pending.finish == .live, !pending.points.isEmpty, !history.contains(where: { $0.id == pending.id }) {
            current = pending
            restoring = true
        }
    }

    func observe(_ reading: PowerReading, at date: Date) {
        guard enabled else { return }
        if let lastDate, date <= lastDate {
            // A sampler result can arrive after a newer power-source notification.
            if lastDate.timeIntervalSince(date) <= 45 { return }
            finish(.interrupted)
        }
        lastDate = date
        guard reading.hasBattery, let connected = reading.externalPower else {
            interrupted = true
            return
        }
        guard let value = reading.percentage, value.isFinite, (0...100).contains(value) else {
            if !connected { finish(.unplugged) }
            interrupted = true
            return
        }
        let percent = Int(value.rounded())
        let charging = connected && reading.isCharging
        let watts = reading.chargingWatts.flatMap { charging && $0 > 0 && $0 < 500 ? $0 : nil }
        var point = ChargeSession.Point(date: date, percent: percent, charging: charging, watts: watts)
        if let active = current {
            let gap = date.timeIntervalSince(active.end)
            if gap < 0 || (restoring && (gap > 120 || !connected || percent < active.endPercent - 1))
                || (gap > 45 && (!connected || percent < active.endPercent - 2 || gap > 43_200)) {
                finish(.interrupted)
            } else {
                point.gap = interrupted || gap > 45
            }
        }
        restoring = false
        interrupted = false
        if var active = current {
            let changed = active.endPercent != percent || active.isCharging != charging
                || active.adapterWatts != reading.adapterWatts && reading.adapterWatts != nil
            if let stopped = active.stoppedAt, date.timeIntervalSince(stopped) >= 300 {
                finish(.stopped)
            } else if !connected && active.stoppedAt != nil {
                finish(.unplugged)
            } else {
                // Don't extend a paused tail as long as AC stays connected.
                if active.stoppedAt == nil || charging || percent != active.endPercent {
                    active.add(point, adapter: reading.adapterWatts)
                    current = active
                }
                if !charging {
                    if percent == 100 { finish(.full) }
                    else if percent >= targetPercent { finish(.target) }
                    else if !connected { finish(.unplugged) }
                }
                if current != nil && (changed || date.timeIntervalSince(checkpoint ?? .distantPast) >= 60) {
                    saveCurrent()
                }
                return
            }
        }
        guard charging else { return }
        current = ChargeSession(first: point, target: targetPercent, adapter: reading.adapterWatts)
        saveCurrent()
    }

    func pause(at date: Date) {
        interrupted = true
        if current != nil { saveCurrent() }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        if !value { finish(.interrupted) }
        enabled = value
        interrupted = true
        defaults.set(value, forKey: Key.enabled)
    }

    /// A journal setting only. It never changes macOS charging policy.
    func setTarget(_ value: Int) {
        guard Self.targets.contains(value), targetPercent != value else { return }
        targetPercent = value
        defaults.set(value, forKey: Key.target)
        guard var active = current else { return }
        active.target = value
        current = active
        if !active.isCharging && active.endPercent >= value { finish(.target) }
        else { saveCurrent() }
    }

    private func finish(_ reason: ChargeSession.Finish) {
        guard var active = current else { return }
        active.finish = reason
        if active.chargingSeconds > 0 || active.gain > 0 {
            history.removeAll { $0.id == active.id || ($0.isImported && $0.start < active.end && active.start < $0.end) }
            history.insert(active, at: 0)
            saveHistory()
        }
        current = nil
        restoring = false
        defaults.removeObject(forKey: Key.live)
        checkpoint = nil
    }

    private func saveCurrent() {
        guard let current, let data = try? JSONEncoder().encode(current) else { return }
        defaults.set(data, forKey: Key.live)
        checkpoint = current.end
    }

    private func saveHistory() {
        if history.count > 100 { history = Array(history.prefix(100)) }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Key.saved) }
    }

    func remove(_ id: UUID) {
        guard history.contains(where: { $0.id == id }) else { return }
        cancelImport()
        history.removeAll { $0.id == id }
        saveHistory()
    }

    func clear() {
        cancelImport()
        history = []
        current = nil
        restoring = false
        interrupted = true
        lastDate = nil
        checkpoint = nil
        defaults.removeObject(forKey: Key.saved)
        defaults.removeObject(forKey: Key.live)
    }

    func importRecent() {
        guard !importing else { return }
        importing = true
        notice = nil
        let token = revision
        importTask = Task { [weak self] in
            do {
                let entries = try await ChargeArchive.load()
                guard let self, self.revision == token else { return }
                let count = self.merge(entries)
                self.notice = count > 0 ? "已补录 \(count) 次" : "没有可补录的新记录"
            } catch {
                guard let self, self.revision == token else { return }
                self.notice = error.localizedDescription
            }
            self?.importing = false
            self?.importTask = nil
        }
    }

    private func cancelImport() {
        revision = UUID()
        importTask?.cancel()
        importTask = nil
        notice = nil
        importing = false
    }

    @discardableResult
    func merge(_ entries: [ChargeArchive.Entry]) -> Int {
        var combined = history
        let original = Set(combined.map(\.id))
        for entry in entries where entry.end > entry.start && entry.startPercent >= 0
            && entry.endPercent <= 100 && entry.startPercent < entry.endPercent {
            guard current.map({ entry.end <= $0.start }) ?? true,
                  !combined.contains(where: { $0.start < entry.end && entry.start < $0.end })
            else { continue }
            combined.append(ChargeSession(archive: entry, target: targetPercent))
        }
        let sorted = Array(combined.sorted { $0.start > $1.start }.prefix(100))
        let added = sorted.filter { !original.contains($0.id) }.count
        if added > 0 {
            history = sorted
            saveHistory()
        }
        return added
    }
}
