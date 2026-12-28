import Foundation
import XCTest
@testable import Qifu

final class FanServiceTests: XCTestCase {
    func testOfflinePayloadAndNoticesIncluded() throws {
        let file = try XCTUnwrap(FanService.resource())
        XCTAssertTrue(FanBridge.supportedBinary(file))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: file.path))
        for (name, type) in [("MacFanPro-LICENSE", "txt"), ("MacFanPro-NOTICE", "md"),
                              ("MacFanPro-swift-argument-parser-LICENSE", "txt")] {
            XCTAssertNotNil(Bundle.main.url(forResource: name, withExtension: type))
        }
    }

    func testRegisteredServiceHasExpectedOwnerAndProtocol() throws {
        let config = try PropertyListSerialization.propertyList(
            from: FanService.configuration(owner: 502), options: [], format: nil)
        let row = try XCTUnwrap(config as? [String: Any])
        XCTAssertEqual(row["Label"] as? String, FanBridge.label)
        XCTAssertEqual(row["ProgramArguments"] as? [String], [FanBridge.tool, "daemon", "--owner-uid", "502"])
        XCTAssertEqual(row["KeepAlive"] as? Bool, true)
        XCTAssertEqual(row["RunAtLoad"] as? Bool, true)
        XCTAssertNotEqual(FanService.configuration(owner: 501), FanService.configuration(owner: 502))
        XCTAssertNil(FanService.script(for: .install, source: nil, owner: 501))
        XCTAssertNil(FanService.script(for: .install, source: URL(fileURLWithPath: "/data"), owner: 0))
        XCTAssertNil(FanService.script(for: .start, source: nil, owner: .max))
    }

    func testResultsAndCancellation() {
        XCTAssertNil(FanService.message(for: "ok"))
        XCTAssertEqual(FanService.message(for: "-128"), "已取消授权。")
        for message in ["", "71", "72", "73", "74", "75", "1", "success"] {
            XCTAssertNotNil(FanService.message(for: message))
        }
    }

    func testRotationalRangeFromStoppedM5() {
        let fan = FanReading(id: 0, rpm: 0, target: 0, minimum: 2317, maximum: 6550, source: .system)
        XCTAssertEqual(FanProbe.available([fan]).selectable, 2317...6550)
        XCTAssertTrue(FanDuration.allCases.contains(.continuous))
        XCTAssertFalse(FanBridge.Query(verb: .set, rpm: 2600).oneshot)
        XCTAssertNoThrow(try FanBridge.validateTemperatures(#"{"temperatures":{"Tp0G":45.1,"Tg0j":44.2}}"#))
        XCTAssertThrowsError(try FanBridge.validateTemperatures(#"{"temperatures":{"Tp0G":88.1}}"#))
        XCTAssertThrowsError(try FanBridge.validateTemperatures(#"{"temperatures":{}}"#))
    }
}
