import AppKit
import SwiftUI
import XCTest

@testable import Qifu

final class ChargingFlowTests: XCTestCase {
    @MainActor private func check(_ body: (ChargeJournal, UserDefaults) throws -> Void) throws {
        let domain = "UndulaTests.Charges." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(ChargeJournal(defaults: defaults), defaults)
    }

    private func time(_ second: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(800_000_000 + second)) }

    private func archive(_ start: Int, duration: Int = 120) -> ChargeArchive.Entry {
        .init(start: time(start), end: time(start + duration), startPercent: 62, endPercent: 80)
    }

    private func power(_ level: Int, charging: Bool = true) -> PowerReading {
        var result = PowerReading()
        result.externalPower = true
        result.hasBattery = true
        result.percentage = Double(level)
        result.isCharging = charging
        result.adapterWatts = 68
        result.chargingWatts = charging ? 24 : nil
        return result
    }

    @MainActor func testArchiveIsIdempotentAndPreservesLiveSession() throws {
        try check { journal, defaults in
            journal.observe(power(78), at: time(800))
            journal.observe(power(79), at: time(825))
            XCTAssertEqual(journal.merge([archive(750), archive(500), archive(500)]), 1)
            journal.observe(power(80, charging: false), at: time(830))
            XCTAssertEqual(journal.merge([archive(750), archive(500)]), 0)
            let restored = ChargeJournal(defaults: defaults)
            XCTAssertEqual(restored.history, journal.history)
            XCTAssertEqual(restored.history.map(\.finish), [.target, .imported])
            XCTAssertNil(restored.history.last?.averageWatts)
            XCTAssertEqual(restored.history.first?.chargingSeconds, 25)
            XCTAssertEqual(restored.history.first?.averageWatts, 24)
        }
    }

    @MainActor func testMaximumHistoryRejectsInvalidEntriesAndRetainsNewest() throws {
        try check { journal, defaults in
            XCTAssertEqual(journal.merge([archive(0, duration: -1), archive(1, duration: 0)]), 0)
            let input = (0...150).map { archive($0 * 300) }
            XCTAssertEqual(journal.merge(input), 100)
            let restored = ChargeJournal(defaults: defaults)
            XCTAssertEqual(restored.history.count, 100)
            XCTAssertEqual(restored.history.last?.start, time(51 * 300))
            XCTAssertEqual(restored.merge(input), 0)
        }
    }

    @MainActor func testGapAndPointCompressionKeepWeightedTotalsAndEndpoints() throws {
        try check { journal, _ in
            for t in 0..<500 {
                journal.observe(power(62 + t % 2), at: time(t))
            }
            journal.pause(at: time(499))
            journal.observe(power(79), at: time(650))
            journal.observe(power(80, charging: false), at: time(670))
            let record = try XCTUnwrap(journal.history.first)
            XCTAssertEqual(record.start, time(0))
            XCTAssertEqual(record.end, time(670))
            XCTAssertLessThanOrEqual(record.points.count, 192)
            XCTAssertTrue(record.hasGap)
            XCTAssertEqual(record.measuredSeconds, 499)
            XCTAssertEqual(record.wattSeconds, 499 * 24)
            XCTAssertEqual(record.finish, .target)
        }
    }

    @MainActor func testPausedConnectionEndsAtFirstStopAndIdleDoesNotDuplicate() throws {
        try check { journal, _ in
            journal.observe(power(61), at: time(0))
            journal.observe(power(62), at: time(20))
            for t in stride(from: 30, to: 540, by: 15) {
                journal.observe(power(62, charging: false), at: time(t))
            }
            XCTAssertEqual(journal.history.count, 1)
            XCTAssertEqual(journal.history.first?.end, time(30))
            XCTAssertEqual(journal.history.first?.finish, .stopped)
            XCTAssertNil(journal.current)
        }
    }

    @MainActor func testTargetDoesNotOverrideRealPowerStateOrMutateSystem() throws {
        let paused = ChargeStatus(power(80, charging: false))
        XCTAssertEqual(paused.description(target: 80), "已达充电上限")
        XCTAssertNil(paused.description(target: 100))
        XCTAssertEqual(ChargeStatus(power(80)).description(target: 80), "正在充电")
        XCTAssertNil(paused.watts)
        try check { journal, _ in
            journal.setTarget(110)
            XCTAssertEqual(journal.targetPercent, 80)
            journal.observe(power(80, charging: false), at: time(0))
            let view = NSHostingView(rootView: ChargeHistoryPage(journal: journal, power: paused, back: {}))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, NSSize(width: 868, height: 468))
            XCTAssertFalse(journal.importing)
            XCTAssertNil(journal.current)
            XCTAssertTrue(journal.history.isEmpty)
        }
    }
}
