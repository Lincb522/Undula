import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class TextLayoutTests: XCTestCase {
    func testNamesPreserveTheEndAndOnlyFlattenLineSeparators() {
        let path = "项目  A/工程\r\nRelease\t配置\u{2028}macOS/🧑🏽‍💻.xcodeproj"
        XCTAssertEqual(SingleLineText.inline(path), "项目  A/工程 Release 配置 macOS/🧑🏽‍💻.xcodeproj")
        let name = String(repeating: "long-project-", count: 11) + "最终版"
        let tool = DeveloperTool.parse("xcodebuild", arguments: ["-project", "/Example/" + name + ".xcodeproj"])
        XCTAssertEqual(tool.project, name)
    }

    @MainActor func testLongValuesStayOneRowAlongsideAFixedReading() {
        func size(_ text: String, width: CGFloat) -> CGSize {
            let row = HStack(spacing: 6) {
                SingleLineText(text)
                Spacer(minLength: 0)
                Text("999 MB/s").fixedSize()
            }
            .font(.system(size: 13)).frame(width: width)
            let view = NSHostingView(rootView: row)
            view.layoutSubtreeIfNeeded()
            return view.fittingSize
        }
        for width: CGFloat in [150, 238, 520] {
            let base = size("任务", width: width)
            let long = size(String(repeating: "中文工程\nDebug/TestProject.xcworkspace ", count: 10), width: width)
            XCTAssertEqual(base.width, width)
            XCTAssertEqual(long.width, width)
            XCTAssertGreaterThan(long.height, 12)
            XCTAssertEqual(long.height, base.height, accuracy: 1)
        }
    }

    func testReadoutsMoveBothNumberAndUnitAcrossBoundaries() {
        XCTAssertEqual(Metric.net.panelValue(0.999), "999 KB/s")
        XCTAssertEqual(Metric.net.panelValue(0.9999), "1.0 MB/s")
        XCTAssertEqual(Metric.net.panelValue(99.94), "99.9 MB/s")
        XCTAssertEqual(Metric.upload.panelValue(99.99), "100 MB/s")
        XCTAssertEqual(Metric.read.panelValue(999.49), "999 MB/s")
        XCTAssertEqual(Metric.write.panelValue(999.99), "1.0 GB/s")
        XCTAssertEqual(Metric.disk.panelValue(15_300), "15.3 TB")
        XCTAssertEqual(Metric.ram.panelValue(512), "512 GB")
        XCTAssertEqual(Metric.power.panelValue(100), "100%")
        XCTAssertEqual(Metric.net.panelValue(nil), "—")
        XCTAssertEqual(Metric.net.display(2_500).unit, "GB/s")
        XCTAssertEqual(Metric.net.display(2_500).number, "2.5")
    }

    func testChargeClockIsUnambiguousAtMidnightAndNoon() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let first = Date(timeIntervalSince1970: 0)
        for locale in ["en_US", "zh_Hans_CN", "ar_EG"] {
            calendar.locale = Locale(identifier: locale)
            XCTAssertEqual(ChargeClock.time(first, calendar: calendar), "00:00:00")
            XCTAssertEqual(ChargeClock.time(first.addingTimeInterval(43200), seconds: false, calendar: calendar), "12:00")
            XCTAssertEqual(ChargeClock.time(first.addingTimeInterval(86399), calendar: calendar), "23:59:59")
        }
    }
}
