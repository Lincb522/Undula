import XCTest

@testable import Qifu

final class AccessoryBatteryTests: XCTestCase {
    func testAcceptsOnlyWholePercentagesIncludingZero() {
        XCTAssertEqual(AccessoryBattery.level(0), 0)
        XCTAssertEqual(AccessoryBattery.level(100), 100)
        XCTAssertEqual(AccessoryBattery.level(NSNumber(value: 73)), 73)
        XCTAssertNil(AccessoryBattery.level(nil))
        for value: Any in [false, -1, 101, 0.5, "52", Double.nan, Double.infinity] {
            XCTAssertNil(AccessoryBattery.level(value))
        }
    }

    func testLabelsUseOnlyGenericHIDUsage() {
        XCTAssertEqual(AccessoryBattery.label(page: 1, usage: 6), "键盘")
        XCTAssertEqual(AccessoryBattery.label(page: 1, usage: 2), "鼠标")
        XCTAssertEqual(AccessoryBattery.label(page: 13, usage: 5), "触控板")
        XCTAssertEqual(AccessoryBattery.label(page: 1, usage: 5), "游戏控制器")
        XCTAssertEqual(AccessoryBattery.label(page: nil, usage: nil), "外设")
    }

    func testIdenticalReadingsDoNotMergeSeparateDevices() {
        let a = AccessoryBattery(id: 6, name: "鼠标", percent: 52)
        let b = AccessoryBattery(id: 2, name: "鼠标", percent: 52)
        let rows = AccessoryBattery.distinct([a, b, b])
        XCTAssertEqual(rows.map(\.id), [2, 6])
        XCTAssertEqual(rows.map(\.name), ["鼠标 1", "鼠标 2"])
        XCTAssertEqual(AccessoryBattery.distinct([a]).first?.name, "鼠标")
    }
}
