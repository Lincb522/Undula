import Foundation
import XCTest

@testable import Qifu

final class UsageRhythmTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_735_732_800)

    func testDistinctActiveMinutesAndCompleteQuietMinute() {
        var r = UsageRhythm()
        r.add(events: 10, at: start)
        r.add(events: 5, at: start.addingTimeInterval(59))
        XCTAssertEqual(r.activeMinutes, 1)
        XCTAssertEqual(r.bars[59], 15)
        XCTAssertNil(r.bars[58])
        r.add(events: 1, at: start.addingTimeInterval(60))
        r.add(events: 0, at: start.addingTimeInterval(179))
        XCTAssertEqual(r.streakMinutes, 2)
        XCTAssertEqual(r.quietMinutes, 0)
        r.add(events: 0, at: start.addingTimeInterval(180))
        XCTAssertEqual(r.streakMinutes, 0)
        XCTAssertEqual(r.quietMinutes, 1)
        r.add(events: 6, at: start.addingTimeInterval(194))
        XCTAssertEqual(r.activeMinutes, 3)
        XCTAssertEqual(r.streakMinutes, 1)
        XCTAssertEqual(r.longestMinutes, 2)
        XCTAssertEqual(r.quietMinutes, 0)
        XCTAssertEqual(Array(r.bars.suffix(4)), [15, 1, 0, 6])
    }

    func testHourWindowAndClockReversal() {
        var r = UsageRhythm()
        for minute in 0...72 {
            r.add(events: minute + 1, at: start.addingTimeInterval(Double(minute * 60)))
        }
        XCTAssertEqual(r.bars.count, 60)
        XCTAssertEqual(r.bars[0], 14)
        XCTAssertEqual(r.date(for: 0), start.addingTimeInterval(13 * 60))
        XCTAssertEqual(r.bars[59], 73)
        XCTAssertEqual(r.streakMinutes, 73)
        XCTAssertEqual(r.activeMinutes, 73)
        XCTAssertNil(r.date(for: 60))
        r.add(events: 0, at: start.addingTimeInterval(14_400))
        XCTAssertTrue(r.bars.allSatisfy { $0 == 0 })
        XCTAssertEqual(r.longestMinutes, 73)
        r.add(events: 1, at: start)
        XCTAssertEqual(r.started, start)
        XCTAssertEqual(r.activeMinutes, 1)
        XCTAssertEqual(r.longestMinutes, 1)
        XCTAssertEqual(r.bars.compactMap { $0 }, [1])
    }

    @MainActor func testSessionLifecycleNeverPersistsRhythm() {
        let name = "QifuRhythmTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var date = start
        var counters = UsageCounters(keys: 200, left: 22, right: 8, scrolls: 40)
        let store = UsageStore(defaults: defaults, now: { date }, timeZone: { .gmt }, read: { counters })
        store.tick()
        XCTAssertNil(store.rhythm.started)
        store.setEnabled(true)
        XCTAssertEqual(store.rhythm.activeMinutes, 0)
        counters.keys += 8
        counters.left += 2
        counters.right += 1
        counters.scrolls += 4
        store.flush()
        XCTAssertEqual(store.rhythm.bars[59], 15)
        let resumed = UsageStore(defaults: defaults, now: { date }, timeZone: { .gmt }, read: { counters })
        resumed.tick()
        XCTAssertEqual(resumed.today.keys, 8)
        XCTAssertEqual(resumed.rhythm.activeMinutes, 0)
        XCTAssertEqual(
            Set(defaults.persistentDomain(forName: name)?.keys.map { $0 } ?? []),
            ["usage.counts.enabled", "usage.daily.v1"])
        store.suspend()
        XCTAssertNil(store.rhythm.started)
        counters.keys += 11
        date.addTimeInterval(185)
        store.resume()
        XCTAssertEqual(store.rhythm.activeMinutes, 0)
        XCTAssertEqual(store.today.keys, 8)
        counters.keys += 2
        store.tick()
        XCTAssertEqual(store.rhythm.activeMinutes, 1)
        store.clear()
        XCTAssertEqual(store.rhythm.activeMinutes, 0)
        XCTAssertEqual(store.today.keys, 0)
        counters.keys += 1
        store.tick()
        store.setEnabled(false)
        XCTAssertNil(store.rhythm.started)
        XCTAssertEqual(store.rhythm.longestMinutes, 0)
        XCTAssertEqual(store.today.keys, 1)
    }

    @MainActor func testDayAndZoneBoundariesDiscardMixedIntervals() {
        let name = "QifuRhythmTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var zone = TimeZone.gmt
        var date = start.addingTimeInterval(43_199)
        var count: UInt32 = 0
        let store = UsageStore(
            defaults: defaults, now: { date }, timeZone: { zone }, read: { UsageCounters(keys: count) })
        store.setEnabled(true)
        count += 10
        store.tick()
        XCTAssertEqual(store.rhythm.streakMinutes, 1)
        date.addTimeInterval(1)
        count += 50
        store.tick()
        XCTAssertEqual(store.rhythm.activeMinutes, 0)
        XCTAssertEqual(store.days[28].keys, 10)
        XCTAssertEqual(store.today.keys, 0)
        count += 3
        store.tick()
        XCTAssertEqual(store.rhythm.bars[59], 3)
        zone = TimeZone(secondsFromGMT: 3600)!
        store.tick()
        XCTAssertEqual(store.rhythm.activeMinutes, 0)
        XCTAssertEqual(store.rhythm.bars.compactMap { $0 }, [0])
    }
}
