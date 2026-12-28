import Foundation
import XCTest

@testable import Qifu

final class ChargeArchiveTests: XCTestCase {
    private func log(_ at: String, _ msg: String, pid: Int = 47) -> String {
        "2026-04-14 11:\(at).100 Df powerd[\(pid):abc] [com.apple.powerd:battery] \(msg)"
    }

    private func record(_ at: String, _ level: Int, state: String = "Charging") -> String {
        log(at, "handleChargingStateUpdate State:\(state) VBUS:1 UISOC:\(level) CHNC:80")
    }

    private func pct(_ at: String, _ last: Int, _ level: Int) -> String {
        log(at, "Battery percentage last \(last) now \(level)")
    }

    private func entries(_ events: [String]) -> [ChargeArchive.Entry] {
        ChargeArchive.parse(events.joined(separator: "\n"))
    }

    func testBackfillSeparatesFastReplugsAndStopsAtLastReading() throws {
        let records = entries([
            record("01:00", 40), record("01:01", 40), pct("04:00", 41, 43),
            log("05:00", "Power Source change. Source:Batt"),
            log("05:02", "Power Source change. Source:AC"), record("05:04", 43),
            pct("09:00", 43, 49), record("12:00", 51, state: "Charging Completed Limited")
        ])
        XCTAssertEqual(records.map(\.startPercent), [43, 40])
        XCTAssertEqual(records.map(\.endPercent), [51, 43])
        let first = try XCTUnwrap(records.last)
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(first.end.timeIntervalSince(first.start), 180)
        XCTAssertEqual(Calendar(identifier: .gregorian).dateComponents(in: utc, from: first.start).hour, 11)
        XCTAssertEqual(try JSONDecoder().decode([ChargeArchive.Entry].self, from: JSONEncoder().encode(records)), records)
    }

    func testNoSessionFromACOnlyOngoingOrFlatLevel() {
        XCTAssertTrue(entries([log("00:00", "Power Source change. Source:AC"),
                               pct("01:00", 80, 80), pct("06:00", 80, 85), log("07:30", "Entering Sleep")]).isEmpty)
        XCTAssertTrue(entries([record("01:00", 80), pct("06:00", 80, 83)]).isEmpty)
        XCTAssertTrue(entries([record("01:00", 80), record("06:00", 80, state: "Charging Completed Limited")]).isEmpty)
    }

    func testNoBridgingSleepClockChangesLogGapsOrPIDChanges() {
        for interruption in [
            log("02:00", "Entering Sleep state"), log("02:00", "Wake from Normal Sleep"),
            log("02:00", "DarkWake from Normal Sleep"), log("00:00", "Battery percentage last 45 now 46"),
            log("02:00", "Battery percentage last 45 now 46", pid: 55), pct("02:00", -1, 46),
            pct("02:00", 45, 120), pct("02:00", 45, 44), "truncated or redacted"
        ] {
            XCTAssertTrue(entries([record("01:00", 45), interruption,
                                   record("03:00", 48, state: "Charging Completed")]).isEmpty)
        }
        XCTAssertTrue(entries([record("01:00", 45), record("21:00", 60, state: "Charging Completed")]).isEmpty)
        XCTAssertTrue(entries([record("01:00", 45), pct("06:00", 45, 48), pct("11:00", 41, 52),
                               log("13:00", "Power Source change. Source:Batt")]).isEmpty)
    }

    func testDeduplicationAndNoSleepDuration() {
        let span = [record("01:00", 62), pct("05:00", 61, 64), log("06:00", "Entering Sleep"),
                    log("20:00", "Wake from Normal Sleep"), pct("25:00", 64, 80)]
        let result = entries(span + span)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.endPercent, 64)
    }
}
