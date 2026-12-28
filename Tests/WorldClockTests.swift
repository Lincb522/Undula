import AppKit
import SwiftUI
import XCTest

@testable import Qifu

final class WorldClockTests: XCTestCase {
    func testSelectionIsUniqueAndBounded() {
        let zones = ["Asia/Shanghai", "Bad/Id", "Asia/Shanghai", "Europe/London", "Asia/Tokyo", "Pacific/Auckland"]
        XCTAssertEqual(WorldClockRules.normalized(zones), ["Asia/Shanghai", "Europe/London", "Asia/Tokyo"])
        XCTAssertTrue(WorldClockRules.normalized(["Bad/Id"]).isEmpty)
    }

    func testOffsetAndDayChangeUseLocalCalendar() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-01-10T11:00:00Z"))
        let early = try XCTUnwrap(TimeZone(secondsFromGMT: -12 * 3600))
        let late = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        XCTAssertEqual(WorldClockRules.dayOffset(at: date, zone: early, local: late), -2)
        XCTAssertEqual(WorldClockRules.dayOffset(at: date, zone: late, local: early), 2)
        XCTAssertEqual(WorldClockRules.dayOffset(at: date, zone: .gmt, local: .gmt), 0)
        let quarter = try XCTUnwrap(TimeZone(secondsFromGMT: 5 * 3600 + 45 * 60))
        XCTAssertEqual(WorldClockRules.clock(at: date, zone: quarter).hour, 16)
        XCTAssertEqual(WorldClockRules.clock(at: date, zone: quarter).minute, 45)
        XCTAssertEqual(WorldClockRules.offset(at: date, zone: quarter), "UTC+5:45")
    }

    func testDSTOffsetsAndClockFaceFollowDate() throws {
        let before = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-03-09T09:59:00Z"))
        let after = before.addingTimeInterval(60)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        XCTAssertEqual(WorldClockRules.clock(at: before, zone: zone).hour, 1)
        XCTAssertEqual(WorldClockRules.clock(at: after, zone: zone).hour, 3)
        XCTAssertEqual(WorldClockRules.offset(at: before, zone: zone), "UTC−8")
        XCTAssertEqual(WorldClockRules.offset(at: after, zone: zone), "UTC−7")
    }

    @MainActor func testCardFitsWithOnlyLocalOrThreeTimeZones() throws {
        let suite = "QifuWorldClockTests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        for zones in [[], ["America/New_York", "Asia/Shanghai", "Europe/London"]] {
            prefs.set(zones, forKey: "hardware.clock.zones")
            let view = NSHostingView(rootView: WorldClocks(defaults: prefs))
            view.frame = CGRect(x: 0, y: 0, width: 426, height: 226)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, CGSize(width: 426, height: 226))
        }
    }
}
