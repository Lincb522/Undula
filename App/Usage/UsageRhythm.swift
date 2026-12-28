import Foundation

/// Only the combined number of events per minute is kept, and only in memory.
/// A nil bar predates this session, while zero denotes an observed quiet minute.
struct UsageRhythm: Equatable, Sendable {
    static let width = 60
    private(set) var bars = [Int?](repeating: nil, count: width)
    private(set) var activeMinutes = 0
    private(set) var streakMinutes = 0
    private(set) var longestMinutes = 0
    private(set) var started: Date?
    private(set) var minute: Int?
    private var lastActive: Int?

    static func index(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 60))
    }

    // The current minute is still open. Neither it nor a partial starting minute
    // should count as a full minute of silence.
    var quietMinutes: Int {
        guard let minute, let started else { return 0 }
        return max(0, minute - (lastActive ?? Self.index(started)) - 1)
    }

    func date(for slot: Int) -> Date? {
        guard let minute, bars.indices.contains(slot) else { return nil }
        return Date(timeIntervalSince1970: Double(minute - Self.width + 1 + slot) * 60)
    }

    mutating func add(events: Int, at date: Date) {
        let index = Self.index(date)
        if let minute, index < minute { self = UsageRhythm() }
        if started == nil { started = date }
        if minute != index {
            let step = min(Self.width, index - (minute ?? (index - 1)))
            bars.removeFirst(step)
            bars.append(contentsOf: repeatElement(0, count: step))
            minute = index
            // Keep the existing streak until one whole minute has passed without input.
            if quietMinutes > 0 { streakMinutes = 0 }
        }
        guard events > 0 else { return }
        if lastActive != index {
            activeMinutes += 1
            streakMinutes += 1
            longestMinutes = max(longestMinutes, streakMinutes)
            lastActive = index
        }
        let slot = Self.width - 1
        bars[slot] = (bars[slot] ?? 0) + events
    }
}
