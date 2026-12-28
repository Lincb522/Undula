import Foundation
import XCTest

@testable import Qifu

@MainActor private final class ChargeFixture {
    private let suite = "QifuTests.ChargeJournal." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private let origin = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 180)

    func open() -> ChargeJournal { ChargeJournal(defaults: defaults) }
    func clean() { defaults.removePersistentDomain(forName: suite) }
    func time(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }

    func sample(
        _ journal: ChargeJournal, _ seconds: Double, _ percent: Int, watts: Double? = nil,
        charging: Bool = true, ac: Bool? = true
    ) {
        var reading = PowerReading()
        reading.hasBattery = true
        reading.percentage = Double(percent)
        reading.externalPower = ac
        reading.onBattery = ac == false
        reading.isCharging = ac == true && charging
        reading.chargingWatts = watts
        reading.adapterWatts = ac == true ? 68 : nil
        reading.systemWatts = 56
        reading.measuredAt = time(seconds)
        journal.observe(reading, at: time(seconds))
    }
}

final class ChargeJournalTests: XCTestCase {
    @MainActor func testChargingPauseResumeAndUnplugKeepOneSessionAndWeightOnlyChargingTime() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        journal.setTarget(100)
        f.sample(journal, 0, 78, watts: 10)
        let id = try XCTUnwrap(journal.current?.id)
        f.sample(journal, 10, 79, watts: 40)
        f.sample(journal, 30, 80, watts: 20)
        f.sample(journal, 35, 80, charging: false)
        f.sample(journal, 45, 80, charging: false)
        XCTAssertEqual(journal.current?.id, id)
        XCTAssertEqual(journal.current?.chargingSeconds, 30)
        XCTAssertTrue(journal.history.isEmpty)
        f.sample(journal, 50, 80, watts: 30)
        f.sample(journal, 70, 81, watts: 15)
        f.sample(journal, 75, 81, ac: false)
        XCTAssertNil(journal.current)
        XCTAssertEqual(journal.history.count, 1)
        let record = try XCTUnwrap(journal.history.first)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.start, f.time(0))
        XCTAssertEqual(record.startPercent, 78)
        XCTAssertEqual(record.endPercent, 81)
        XCTAssertEqual(record.chargingSeconds, 50)
        XCTAssertEqual(record.adapterWatts, 68)
        XCTAssertEqual(record.peakWatts, 40)
        // (10 W × 10 s + 40 W × 20 s + 30 W × 20 s) / 50 s
        XCTAssertEqual(try XCTUnwrap(record.averageWatts), 30, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(record.points.count, 2)
        XCTAssertEqual(f.open().history.first?.id, id)
    }

    @MainActor func testACAtChargeLimitOrFullNeverCreatesACompletedCharge() {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        for (index, level) in [70, 80, 100].enumerated() {
            let start = Double(index) * 50
            f.sample(journal, start, level, charging: false)
            f.sample(journal, start + 30, level, charging: false)
            XCTAssertNil(journal.current)
            f.sample(journal, start + 35, level, ac: false)
            XCTAssertNil(journal.current)
            XCTAssertTrue(journal.history.isEmpty)
        }
        XCTAssertTrue(f.open().history.isEmpty)
    }

    @MainActor func testStopsAtDefaultEightyBeforeUnplugAndDoesNotDuplicateWhileIdle() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        XCTAssertEqual(journal.targetPercent, 80)
        f.sample(journal, 0, 78, charging: false)
        XCTAssertNil(journal.current)
        f.sample(journal, 10, 78, watts: 24)
        f.sample(journal, 30, 79, watts: 18)
        f.sample(journal, 40, 80, charging: false)
        XCTAssertNil(journal.current)
        let completed = try XCTUnwrap(journal.history.first)
        XCTAssertEqual(completed.start, f.time(10))
        XCTAssertEqual(completed.end, f.time(40))
        XCTAssertEqual(completed.startPercent, 78)
        XCTAssertEqual(completed.endPercent, 80)
        XCTAssertEqual(completed.chargingSeconds, 20)

        let restored = f.open()
        f.sample(restored, 50, 80, charging: false)
        f.sample(restored, 90, 80, charging: false)
        f.sample(restored, 110, 80, ac: false)
        XCTAssertNil(restored.current)
        XCTAssertEqual(restored.history.map(\.id), [completed.id])
        XCTAssertEqual(restored.history.first?.end, f.time(40))
    }

    @MainActor func testSmallTopUpAfterReachingLimitIsASeparateChargeWithoutUnplugging() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 78, watts: 20)
        f.sample(journal, 20, 79, watts: 12)
        f.sample(journal, 30, 80, charging: false)
        let first = try XCTUnwrap(journal.history.first?.id)
        f.sample(journal, 55, 79, charging: false)
        XCTAssertNil(journal.current)
        f.sample(journal, 70, 79, watts: 8)
        let next = try XCTUnwrap(journal.current?.id)
        XCTAssertNotEqual(first, next)
        f.sample(journal, 85, 79, watts: 7)
        f.sample(journal, 95, 80, charging: false)
        XCTAssertNil(journal.current)
        XCTAssertEqual(journal.history.map(\.id), [next, first])
        XCTAssertEqual(journal.history.first?.startPercent, 79)
        XCTAssertEqual(journal.history.first?.endPercent, 80)
        XCTAssertEqual(journal.history.first?.chargingSeconds, 15)
    }

    @MainActor func testPercentageAloneNeverEndsAnActiveCharge() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 79, watts: 20)
        let id = try XCTUnwrap(journal.current?.id)
        f.sample(journal, 20, 80, watts: 18)
        f.sample(journal, 40, 81, watts: 17)
        XCTAssertEqual(journal.current?.id, id)
        XCTAssertTrue(journal.history.isEmpty)
        f.sample(journal, 45, 81, charging: false)
        XCTAssertNil(journal.current)
        XCTAssertEqual(journal.history.map(\.id), [id])
        XCTAssertEqual(journal.history.first?.endPercent, 81)
    }

    @MainActor func testHigherTargetPersistsAndArchivesAtFullChargeWhileStillPluggedIn() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        f.open().setTarget(100)
        let journal = f.open()
        XCTAssertEqual(journal.targetPercent, 100)
        f.sample(journal, 0, 98, watts: 10)
        f.sample(journal, 15, 99, watts: 8)
        let id = try XCTUnwrap(journal.current?.id)
        f.sample(journal, 20, 99, charging: false)
        XCTAssertEqual(journal.current?.id, id)
        XCTAssertTrue(journal.history.isEmpty)
        f.sample(journal, 30, 99, watts: 6)
        f.sample(journal, 50, 100, charging: false)
        XCTAssertNil(journal.current)
        XCTAssertEqual(journal.history.map(\.id), [id])
        XCTAssertEqual(journal.history.first?.endPercent, 100)
        journal.setTarget(80)
        XCTAssertEqual(f.open().targetPercent, 80)
    }

    @MainActor func testUnknownSourceDoesNotCreateOrEndAConnection() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 60, ac: nil)
        XCTAssertNil(journal.current)
        f.sample(journal, 5, 60, watts: 15)
        f.sample(journal, 25, 61, watts: 17)
        let id = try XCTUnwrap(journal.current?.id)
        journal.observe(PowerReading(), at: f.time(26))
        f.sample(journal, 30, 61, ac: nil)
        XCTAssertEqual(journal.current?.id, id)
        XCTAssertTrue(journal.history.isEmpty)
        f.sample(journal, 35, 61, ac: false)
        XCTAssertEqual(journal.history.map(\.id), [id])
    }

    @MainActor func testMissingBatteryPowerDoesNotUseAdapterOrSystemLoadAsChargingPower() {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 20)
        f.sample(journal, 10, 21)
        XCTAssertEqual(journal.current?.chargingSeconds, 10)
        XCTAssertEqual(journal.current?.adapterWatts, 68)
        XCTAssertNil(journal.current?.peakWatts)
        XCTAssertNil(journal.current?.averageWatts)
        f.sample(journal, 20, 21, watts: 25)
        f.sample(journal, 30, 22)
        XCTAssertNil(journal.current?.averageWatts)
        XCTAssertEqual(journal.current?.peakWatts, 25)
        XCTAssertEqual(journal.current?.chargingSeconds, 30)
    }

    @MainActor func testChargeTimeStopsAtLongObservationGap() {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 40, watts: 20)
        f.sample(journal, 45, 41, watts: 20)
        XCTAssertEqual(journal.current?.chargingSeconds, 45)
        f.sample(journal, 91, 43, watts: 25)
        f.sample(journal, 101, 44, watts: 25)
        let completed = journal.history.reduce(0.0) { $0 + $1.chargingSeconds }
        XCTAssertEqual(completed + (journal.current?.chargingSeconds ?? 0), 55)
    }

    @MainActor func testPauseAndQuickRestartPreserveConnectionWithoutCountingTimeAway() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 130, 50, watts: 12)
        f.sample(journal, 145, 51, watts: 40)
        let id = try XCTUnwrap(journal.current?.id)
        journal.pause(at: f.time(145))
        let restored = f.open()
        f.sample(restored, 165, 51, watts: 12)
        f.sample(restored, 175, 52, watts: 24)
        let record = try XCTUnwrap(restored.current)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.startPercent, 50)
        XCTAssertEqual(record.endPercent, 52)
        XCTAssertEqual(record.chargingSeconds, 25)
        XCTAssertEqual(try XCTUnwrap(record.averageWatts), 12, accuracy: 0.0001)
        XCTAssertTrue(restored.history.isEmpty)
    }

    @MainActor func testDisabledJournalRemembersOptOutAndDoesNotBackfill() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        f.sample(journal, 0, 50)
        f.sample(journal, 20, 51)
        f.sample(journal, 25, 51, ac: false)
        let id = try XCTUnwrap(journal.history.first?.id)
        journal.setEnabled(false)
        let restored = f.open()
        XCTAssertFalse(restored.enabled)
        f.sample(restored, 30, 51)
        f.sample(restored, 40, 52)
        XCTAssertNil(restored.current)
        XCTAssertEqual(restored.history.map(\.id), [id])
        restored.setEnabled(true)
        f.sample(restored, 60, 53)
        XCTAssertEqual(restored.current?.start, f.time(60))
        XCTAssertEqual(restored.current?.chargingSeconds, 0)
        XCTAssertTrue(f.open().enabled)
    }

    @MainActor func testNewestFirstAndRemovalAndClearSurviveRelaunch() throws {
        let f = ChargeFixture()
        defer { f.clean() }
        let journal = f.open()
        var ids: [UUID] = []
        for start in [0.0, 60.0] {
            f.sample(journal, start, 50)
            ids.append(try XCTUnwrap(journal.current?.id))
            f.sample(journal, start + 30, 51)
            f.sample(journal, start + 40, 51, ac: false)
        }
        XCTAssertEqual(journal.history.map(\.id), Array(ids.reversed()))
        journal.remove(ids[0])
        XCTAssertEqual(f.open().history.map(\.id), [ids[1]])
        f.sample(journal, 150, 55)
        let previous = try XCTUnwrap(journal.current?.id)
        journal.clear()
        XCTAssertNil(journal.current)
        XCTAssertTrue(journal.history.isEmpty)
        let restored = f.open()
        f.sample(restored, 160, 56)
        XCTAssertTrue(restored.history.isEmpty)
        XCTAssertNotEqual(restored.current?.id, previous)
        XCTAssertEqual(restored.current?.startPercent, 56)
    }
}
