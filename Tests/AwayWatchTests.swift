import AppKit
import XCTest
@testable import Qifu

final class AwayWatchTests: XCTestCase {
    private func time(_ second: Double) -> Date { Date(timeIntervalSince1970: 1000 + second) }

    @MainActor func testOnlyObserveWhileArmedAndClearOnReplacement() {
        let center = NotificationCenter()
        let watch = AwayWatch(center: center)
        let events: [(Notification.Name, AwayWatch.Kind)] = [
            (NSWorkspace.screensDidSleepNotification, .screenSleep),
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.didWakeNotification, .wake),
            (NSWorkspace.screensDidWakeNotification, .screenWake),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionActive),
            (NSWorkspace.didMountNotification, .mount),
            (NSWorkspace.didUnmountNotification, .unmount),
        ]
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        XCTAssertFalse(watch.isRunning)
        XCTAssertTrue(watch.entries.isEmpty)
        watch.start(at: time(0))
        for (name, kind) in events {
            center.post(name: name, object: nil)
            XCTAssertEqual(watch.entries.first?.kind, kind)
        }
        XCTAssertEqual(watch.entries.count, events.count)
        watch.start(at: time(5))
        XCTAssertEqual(watch.startedAt, time(0))
        watch.stop()
        let end = watch.endedAt
        watch.stop()
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        XCTAssertFalse(watch.isRunning)
        XCTAssertEqual(watch.endedAt, end)
        XCTAssertEqual(watch.entries.count, events.count)
        watch.start()
        XCTAssertTrue(watch.entries.isEmpty)
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        XCTAssertEqual(watch.entries.first?.count, 1)
        watch.clear()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertNil(watch.startedAt)
        XCTAssertNil(watch.endedAt)
        XCTAssertFalse(watch.isRunning)
        XCTAssertTrue(watch.entries.isEmpty)
    }

    @MainActor func testUnknownPowerAndDelayedSamplesDoNotInventTransitions() {
        let watch = AwayWatch(center: NotificationCenter())
        watch.start(at: time(0))
        watch.power(external: false, at: time(-1))
        watch.power(external: nil, at: time(1))
        watch.power(external: true, at: time(2))
        watch.power(external: true, at: time(4))
        watch.power(external: false, at: time(3))
        XCTAssertTrue(watch.entries.isEmpty)
        watch.power(external: nil, at: time(5))
        watch.power(external: false, at: time(6))
        watch.power(external: false, at: time(7))
        watch.power(external: true, at: time(8))
        watch.stop(at: time(9))
        watch.power(external: false, at: time(10))
        XCTAssertEqual(watch.entries.map(\.kind), [.plugged, .unplugged])
        XCTAssertEqual(watch.endedAt, time(9))
        watch.start(at: time(11), external: false)
        watch.power(external: true, at: time(12))
        XCTAssertEqual(watch.entries.map(\.kind), [.plugged])
    }

    @MainActor func testCoalesceOnlyMatchingBurstsAndKeepNewestFirst() {
        let watch = AwayWatch(center: NotificationCenter())
        watch.start(at: time(0))
        watch.record(.screenWake, at: time(1))
        watch.record(.wake, at: time(1.2))
        watch.record(.screenWake, at: time(1.5))
        watch.record(.screenSleep, at: time(1.6))
        watch.record(.screenWake, at: time(1.7))
        watch.record(.mount, at: time(7))
        watch.record(.mount, at: time(9))
        watch.record(.mount, at: time(9.1))
        watch.record(.sessionInactive, at: time(4))
        XCTAssertEqual(watch.entries.map(\.kind),
                       [.mount, .mount, .sessionInactive, .screenWake, .screenSleep, .wake, .screenWake])
        XCTAssertEqual(watch.entries.map(\.count), [1, 2, 1, 1, 1, 1, 2])
        XCTAssertEqual(watch.entries.map(\.date), [9.1, 7, 4, 1.7, 1.6, 1.2, 1].map(time))
    }

    @MainActor func testKeepBoundedInMemoryWindowAndResetOverflowIndicator() {
        let watch = AwayWatch(center: NotificationCenter())
        watch.start(at: time(0))
        for i in 0...AwayWatch.limit {
            watch.record(.wake, at: time(Double(i) * 3))
        }
        XCTAssertTrue(watch.clipped)
        XCTAssertEqual(watch.entries.count, AwayWatch.limit)
        XCTAssertEqual(watch.entries.last?.date, time(3))
        watch.clear()
        XCTAssertFalse(watch.clipped)
        XCTAssertTrue(watch.entries.isEmpty)
    }
}
