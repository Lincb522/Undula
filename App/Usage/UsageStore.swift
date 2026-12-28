import CoreGraphics
import Foundation
import Observation

struct UsageDay: Identifiable, Codable, Equatable, Sendable {
    var date: Date
    var keys = 0
    var left = 0
    var right = 0
    var scrolls = 0
    var movement = 0.0
    var scrollDistance = 0.0
    var id: Date { date }
    var clicks: Int { left + right }

    fileprivate var hasData: Bool {
        keys > 0 || clicks > 0 || scrolls > 0 || movement > 0 || scrollDistance > 0
    }

    fileprivate var valid: Bool {
        [keys, left, right, scrolls].allSatisfy { (0...Int(UInt32.max)).contains($0) }
            && [movement, scrollDistance].allSatisfy { $0.isFinite && $0 >= 0 }
    }
}

/// Cumulative totals only. No keyboard event access, key codes or application identifiers.
struct UsageCounters: Equatable {
    var keys: UInt32 = 0
    var left: UInt32 = 0
    var right: UInt32 = 0
    var scrolls: UInt32 = 0

    static func system() -> Self {
        func count(_ type: CGEventType) -> UInt32 {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
        }
        return Self(
            keys: count(.keyDown), left: count(.leftMouseDown),
            right: count(.rightMouseDown), scrolls: count(.scrollWheel))
    }

    func addChange(from old: Self, to day: inout UsageDay) {
        func delta(_ current: UInt32, _ previous: UInt32) -> Int {
            let change = current &- previous
            // A wrap near UInt32.max yields a small positive difference. A reset or
            // a new session can produce a huge jump in either direction.
            return change <= 1_000_000 ? Int(change) : 0
        }
        day.keys += delta(keys, old.keys)
        day.left += delta(left, old.left)
        day.right += delta(right, old.right)
        day.scrolls += delta(scrolls, old.scrolls)
    }
}

@MainActor protocol UsageDistanceProvider: AnyObject {
    var available: Bool { get }
    func start()
    func stop()
    func take() -> (movement: Double, scroll: Double)
    func discard()
}
extension PointerDistance: UsageDistanceProvider {}

@MainActor @Observable final class UsageStore {
    private enum Key {
        static let enabled = "usage.counts.enabled"
        static let totals = "usage.daily.v1"
        static let distance = "usage.distanceEnabled"
    }
    let defaults: UserDefaults
    let pointer: any UsageDistanceProvider
    private(set) var distanceEnabled = false
    var distanceAvailable: Bool { pointer.available }
    private let now: () -> Date
    private let read: () -> UsageCounters
    private let timeZone: () -> TimeZone

    private(set) var enabled: Bool
    private(set) var days: [UsageDay] = []
    private(set) var rhythm = UsageRhythm()
    var today: UsageDay { days[days.count - 1] }

    @ObservationIgnored private var calendar = Calendar(identifier: .gregorian)
    @ObservationIgnored private var interval: DateInterval
    @ObservationIgnored private var previous: UsageCounters?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var pointerStarted = false
    @ObservationIgnored private var pendingMovement = 0.0
    @ObservationIgnored private var pendingScroll = 0.0
    @ObservationIgnored private var changed = false
    @ObservationIgnored private var lastWrite: Date

    init(
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
        timeZone: @escaping () -> TimeZone = { .current },
        pointer: (any UsageDistanceProvider)? = nil,
        read: @escaping () -> UsageCounters = UsageCounters.system
    ) {
        let date = now()
        self.defaults = defaults
        self.pointer = pointer ?? PointerDistance()
        self.now = now
        self.read = read
        self.timeZone = timeZone
        self.lastWrite = date
        self.interval = DateInterval(start: date, duration: 0)
        let active = defaults.bool(forKey: Key.enabled)
        self.enabled = active
        self.distanceEnabled = active && defaults.bool(forKey: Key.distance)
        let saved =
            defaults.data(forKey: Key.totals)
            .flatMap {
                try? JSONDecoder().decode([Int: UsageDay].self, from: $0)
            } ?? [:]
        rebuild(at: date, saved: saved)
        if changed { save(at: date) }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        if !value {
            flush()
            distanceEnabled = false
            defaults.removeObject(forKey: Key.distance)
            stopPointer()
        }
        rhythm = UsageRhythm()
        enabled = value
        defaults.set(value, forKey: Key.enabled)
        previous = nil
        if value { tick() }
    }

    func setDistanceEnabled(_ value: Bool) {
        guard enabled else { return }
        if !value {
            if distanceEnabled { flush() }
            stopPointer()
        }
        distanceEnabled = value
        defaults.set(value, forKey: Key.distance)
        if value && !paused { startPointer() }
    }

    private func startPointer() {
        guard !pointerStarted else { return }
        pointerStarted = true
        pointer.start()
    }

    private func stopPointer() {
        if pointerStarted { pointer.stop() }
        pointerStarted = false
        pendingMovement = 0
        pendingScroll = 0
    }

    func suspend() {
        guard !paused else { return }
        flush()
        paused = true
        rhythm = UsageRhythm()
        previous = nil
        stopPointer()
    }

    func resume() {
        guard paused else { return }
        paused = false
        tick()
    }

    /// Distances are accumulated in display points without storing locations or paths.
    /// Publish once per tick rather than invalidating views for every small movement.
    func addDistance(movement: Double, scroll: Double) {
        guard enabled, distanceEnabled, !paused else { return }
        if movement > 0, (pendingMovement + movement).isFinite { pendingMovement += movement }
        if scroll > 0, (pendingScroll + scroll).isFinite { pendingScroll += scroll }
    }

    func tick() {
        let date = now()
        let rollover = date < interval.start || date >= interval.end || calendar.timeZone != timeZone()
        if rollover {
            rebuild(at: date, saved: totals())
            rhythm = UsageRhythm()
            // A cumulative delta spanning midnight cannot be split accurately.
            previous = nil
            pendingMovement = 0
            pendingScroll = 0
            if pointerStarted { pointer.discard() }
        }
        if enabled && !paused {
            if distanceEnabled {
                startPointer()
                let delta = pointer.take()
                addDistance(movement: delta.movement, scroll: delta.scroll)
            }
            let counters = read()
            var current = today
            if let previous { counters.addChange(from: previous, to: &current) }
            let events =
                (current.keys - today.keys) + (current.clicks - today.clicks)
                + (current.scrolls - today.scrolls)
            if events > 0 || rhythm.minute != UsageRhythm.index(date) {
                rhythm.add(events: events, at: date)
            }
            previous = counters
            if (current.movement + pendingMovement).isFinite { current.movement += pendingMovement }
            if (current.scrollDistance + pendingScroll).isFinite { current.scrollDistance += pendingScroll }
            pendingMovement = 0
            pendingScroll = 0
            if current != today {
                days[days.count - 1] = current
                changed = true
            }
        }
        let elapsed = date.timeIntervalSince(lastWrite)
        if changed && (rollover || elapsed >= 15 || elapsed < 0) { save(at: date) }
    }

    func flush() {
        tick()
        if changed { save(at: now()) }
    }

    /// Clear just this feature's data, preserving the user's opt-in and other settings.
    func clear() {
        defaults.removeObject(forKey: Key.totals)
        if pointerStarted { pointer.discard() }
        pendingMovement = 0
        pendingScroll = 0
        previous = nil
        changed = false
        lastWrite = now()
        rebuild(at: lastWrite, saved: [:])
        rhythm = UsageRhythm()
        if enabled && !paused {
            previous = read()
            rhythm.add(events: 0, at: lastWrite)
        }
    }

    // Use local calendar dates, not fixed 24-hour intervals. Persist by civil day
    // so a change in time zone does not relabel the recorded history.
    private func key(for date: Date) -> Int {
        let fields = calendar.dateComponents([.year, .month, .day], from: date)
        return (fields.year ?? 0) * 10_000 + (fields.month ?? 0) * 100 + (fields.day ?? 0)
    }

    private func rebuild(at date: Date, saved: [Int: UsageDay]) {
        calendar.timeZone = timeZone()
        interval = calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 60)
        var retained = 0
        days = (-29...0)
            .map { offset in
                let point = calendar.date(byAdding: .day, value: offset, to: date) ?? date
                let midnight = calendar.startOfDay(for: point)
                guard var day = saved[key(for: point)], day.valid else { return UsageDay(date: midnight) }
                retained += 1
                day.date = midnight
                return day
            }
        changed = changed || saved.count != retained
    }

    private func totals() -> [Int: UsageDay] {
        var entries: [Int: UsageDay] = [:]
        for day in days where day.hasData { entries[key(for: day.date)] = day }
        return entries
    }

    private func save(at date: Date) {
        let entries = totals()
        if entries.isEmpty {
            defaults.removeObject(forKey: Key.totals)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Key.totals)
        } else {
            return
        }
        changed = false
        lastWrite = date
    }
}
