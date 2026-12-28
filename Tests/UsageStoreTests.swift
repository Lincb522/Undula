import Foundation
import XCTest

@testable import Qifu

@MainActor private final class UsageTestSource: UsageDistanceProvider {
    let suite = "QifuUsageTests." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    var now = Date(timeIntervalSince1970: 1_735_732_800)  // 2025-01-01 12:00 UTC
    var zone = TimeZone(secondsFromGMT: 0)!
    var counters = UsageCounters()
    var reads = 0
    var available = true
    var starts = 0
    var stops = 0
    var movement = 0.0
    var scroll = 0.0
    func start() { starts += 1 }
    func stop() {
        stops += 1
        discard()
    }
    func take() -> (movement: Double, scroll: Double) {
        defer { discard() }
        return (movement, scroll)
    }
    func discard() {
        movement = 0
        scroll = 0
    }
    func create() -> UsageStore {
        UsageStore(defaults: defaults, now: { self.now }, timeZone: { self.zone }, pointer: self) {
            self.reads += 1
            return self.counters
        }
    }
    func clean() { defaults.removePersistentDomain(forName: suite) }
}

final class UsageStoreTests: XCTestCase {
    @MainActor func testDisabledAndRestoredSessionsNeverBackfill() {
        let source = UsageTestSource()
        defer { source.clean() }
        let store = source.create()
        source.counters = UsageCounters(keys: 850, left: 10, right: 7, scrolls: 1290)
        store.setDistanceEnabled(true)
        store.tick()
        store.flush()
        XCTAssertEqual(source.reads, 0)
        XCTAssertEqual(source.starts, 0)
        XCTAssertFalse(store.enabled)
        XCTAssertFalse(store.distanceEnabled)
        XCTAssertEqual(store.days.count, 30)
        XCTAssertEqual(store.today.keys, 0)

        store.setEnabled(true)
        source.counters = UsageCounters(keys: 859, left: 15, right: 9, scrolls: 1323)
        source.now.addTimeInterval(16)
        store.tick()
        XCTAssertEqual(store.today.keys, 9)
        XCTAssertEqual(store.today.left, 5)
        XCTAssertEqual(store.today.right, 2)
        XCTAssertEqual(store.today.clicks, 7)
        XCTAssertEqual(store.today.scrolls, 33)

        source.counters.keys += 600
        let next = source.create()
        XCTAssertTrue(next.enabled)
        next.tick()
        XCTAssertEqual(next.today.keys, 9)
        source.counters.keys += 3
        next.setEnabled(false)
        let reads = source.reads
        source.counters.keys += 50
        next.tick()
        XCTAssertEqual(source.reads, reads)
        next.setEnabled(true)
        next.tick()
        XCTAssertEqual(next.today.keys, 12)
    }

    @MainActor func testCounterWrapAndIndependentCounterResets() {
        let source = UsageTestSource()
        defer { source.clean() }
        let store = source.create()
        source.counters = UsageCounters(keys: .max - 1, left: 35, right: 3, scrolls: 2)
        store.setEnabled(true)
        source.counters = UsageCounters(keys: 2, left: 1, right: 4, scrolls: .max)
        store.tick()
        XCTAssertEqual(store.today.keys, 4)
        XCTAssertEqual(store.today.left, 0)
        XCTAssertEqual(store.today.right, 1)
        XCTAssertEqual(store.today.scrolls, 0)
        source.counters.left += 2
        store.tick()
        XCTAssertEqual(store.today.left, 2)
    }

    @MainActor func testSleepAndDistanceOptInAndClear() {
        let source = UsageTestSource()
        defer { source.clean() }
        let store = source.create()
        store.setEnabled(true)
        store.tick()
        XCTAssertEqual(source.starts, 0)
        store.setDistanceEnabled(true)
        source.movement = 45
        source.scroll = 330
        store.addDistance(movement: -1, scroll: .nan)
        store.suspend()
        store.suspend()
        XCTAssertEqual(source.starts, 1)
        XCTAssertEqual(source.stops, 1)
        XCTAssertEqual(store.today.movement, 45)
        XCTAssertEqual(store.today.scrollDistance, 330)
        source.counters.keys += 60
        store.tick()
        store.resume()
        store.resume()
        XCTAssertEqual(source.starts, 2)
        XCTAssertEqual(store.today.keys, 0)

        source.counters.keys += 2
        source.movement = 123
        store.clear()
        XCTAssertTrue(store.enabled)
        XCTAssertTrue(store.distanceEnabled)
        store.tick()
        XCTAssertEqual(store.today.keys, 0)
        XCTAssertEqual(store.today.movement, 0)
        XCTAssertEqual(store.today.scrollDistance, 0)
        store.setEnabled(false)
        XCTAssertFalse(store.distanceEnabled)
        XCTAssertEqual(source.stops, 2)
        let next = source.create()
        XCTAssertFalse(next.enabled)
        XCTAssertFalse(next.distanceEnabled)
        XCTAssertTrue(next.days.allSatisfy { $0.movement == 0 && $0.scrollDistance == 0 && $0.keys == 0 })
    }

    @MainActor func testCalendarWindowRetentionAcrossLocalMidnightAndDST() {
        let source = UsageTestSource()
        defer { source.clean() }
        source.zone = TimeZone(identifier: "America/Los_Angeles")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source.zone
        source.now = calendar.date(
            from: DateComponents(year: 2025, month: 3, day: 9, hour: 23, minute: 59, second: 59))!
        let store = source.create()
        store.setEnabled(true)
        store.setDistanceEnabled(true)
        source.counters.keys += 43
        source.movement = 120
        store.tick()
        source.movement = 20
        source.now.addTimeInterval(1)
        store.tick()
        XCTAssertEqual(store.today.keys, 0)
        XCTAssertEqual(store.days[28].keys, 43)
        XCTAssertEqual(store.days[28].movement, 120)
        XCTAssertEqual(store.today.movement, 0)
        XCTAssertEqual(store.today.date.timeIntervalSince(store.days[28].date), 23 * 3600)
        source.counters.keys += 12
        store.flush()
        source.now.addTimeInterval(29 * 86400)
        let next = source.create()
        XCTAssertEqual(next.days.count, 30)
        XCTAssertEqual(next.days.first?.keys, 12)
        XCTAssertEqual(next.days.reduce(0) { $0 + $1.keys }, 12)
        XCTAssertEqual(Set(next.days.map(\.id)).count, 30)
        source.now.addTimeInterval(86400)
        next.tick()
        XCTAssertTrue(next.days.allSatisfy { $0.keys == 0 })
    }

    @MainActor func testDistancePreferencePersistsWithoutStartingOnInit() {
        let source = UsageTestSource()
        defer { source.clean() }
        let store = source.create()
        store.setEnabled(true)
        store.setDistanceEnabled(true)
        source.scroll = 91
        store.suspend()
        let next = source.create()
        XCTAssertTrue(next.distanceEnabled)
        XCTAssertEqual(source.starts, 1)
        next.tick()
        XCTAssertEqual(source.starts, 2)
        XCTAssertEqual(next.today.scrollDistance, 91)
        next.setDistanceEnabled(false)
        next.tick()
        XCTAssertEqual(source.stops, 2)
        XCTAssertTrue(next.enabled)
        XCTAssertFalse(next.distanceEnabled)
    }
}
