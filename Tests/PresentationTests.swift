import AppKit
import SwiftUI
import XCTest

@testable import Qifu

final class PresentationTests: XCTestCase {
    func testCoveredDashboardKeepsSamplingWithoutPanel() {
        func cadence(open: Bool, exposed: Bool = false, panel: Bool = false,
                     expanded: Bool = false, recording: Bool = false, interval: Int = 1) -> Int? {
            SamplingPolicy(dashboardOpen: open, exposed: exposed, panelShown: panel,
                           expanded: expanded, recording: recording, interval: interval).cadence
        }
        XCTAssertEqual(cadence(open: true), 3)
        XCTAssertEqual(cadence(open: true, interval: 5), 5)
        XCTAssertEqual(cadence(open: true, exposed: true), 1)
        XCTAssertNil(cadence(open: false))
        XCTAssertEqual(cadence(open: false, panel: true), 3)
        XCTAssertEqual(cadence(open: false, panel: true, expanded: true), 1)
        XCTAssertEqual(cadence(open: false, recording: true, interval: 5), 1)
    }

    @MainActor func testNotchEnclosesCameraAtBothSizes() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        XCTAssertFalse(model.wrapped)
        for (width, height) in [(185.0, 32.0), (200.0, 36.0), (163.0, 28.0)] {
            model.cutoutWidth = width
            model.cutoutHeight = height
            XCTAssertTrue(model.wrapped)
            for open in [false, true] {
                let w = open ? model.openedWidth : model.closedWidth
                let h = open ? model.openedHeight : model.closedHeight
                let path = Housing(radius: open ? 29 : 14).path(in: CGRect(x: 0, y: 0, width: w, height: h))
                XCTAssertGreaterThanOrEqual((w - width) / 2 - ear, 62)
                XCTAssertGreaterThan(h, height)
                for x in [(w - width) / 2, w / 2, (w + width) / 2] {
                    for y in [0.5, height / 2, height, height + 1] {
                        XCTAssertTrue(path.contains(CGPoint(x: x, y: y)))
                    }
                }
            }
        }
    }

    @MainActor func testAllDashboardPagesFitWindow() {
        let model = Monitor()
        model.windowVisible = false
        defer { model.fans.shutdown() }
        for page in Feature.allCases {
            model.feature = page
            let view = NSHostingView(rootView: Dashboard(model: model))
            view.frame = CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, CGSize(width: mainWidth, height: mainHeight), page.title)
        }
    }

    @MainActor func testDashboardBackgroundIsOpaqueInsideAndTransparentAtRoundedCorners() throws {
        let renderer = ImageRenderer(
            content: DashboardBackground().frame(width: mainWidth, height: mainHeight)
                .environment(\.colorScheme, .light)
        )
        renderer.scale = 1
        renderer.isOpaque = false
        let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(pixels.pixelsWide, Int(mainWidth))
        XCTAssertEqual(pixels.pixelsHigh, Int(mainHeight))
        for x in [100, Int(mainWidth / 2), Int(mainWidth) - 48] {
            for y in [48, Int(mainHeight / 2), Int(mainHeight) - 48] {
                let color = try XCTUnwrap(pixels.colorAt(x: x, y: y))
                XCTAssertEqual(color.alphaComponent, 1, "Interior pixel (\(x), \(y))")
            }
        }
        for x in [0, Int(mainWidth) - 1] {
            for y in [0, Int(mainHeight) - 1] {
                let color = try XCTUnwrap(pixels.colorAt(x: x, y: y))
                XCTAssertEqual(color.alphaComponent, 0, "Corner pixel (\(x), \(y))")
            }
        }
    }

    func testToolQueriesKeepOnlyTaskMetadata() {
        let task = DeveloperTool.parse(
            "xcodebuild",
            arguments: [
                "-workspace", "/example/Demo.xcworkspace", "-scheme", "Demo Mac", "test", "-destination",
                "platform=macOS",
                "SOME_SETTING=irrelevant",
            ])
        XCTAssertEqual(task.kind, "测试")
        XCTAssertEqual(task.project, "Demo")
        XCTAssertEqual(task.scheme, "Demo Mac")
        XCTAssertFalse(task.matches("irrelevant"))
        XCTAssertFalse(task.matches("/example/"))
        XCTAssertTrue(task.matches("demo mac"))
    }

    func testSupervisionIsRequiredAndReadbackIsConservative() throws {
        let request = FanBridge.Query(verb: .set, rpm: 3800)
        let json = try JSONEncoder().encode(request)
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(fields["oneshot"] as? Bool, false)
        XCTAssertEqual(fields["v"] as? Int, 1)
        XCTAssertEqual(fields["rpm"] as? Int, 3800)
        XCTAssertTrue(FanBridge.State(command: "set 3800", owner: "app", safetySuspended: false).owns(3800))
        XCTAssertFalse(FanBridge.State(command: "set 3800", owner: "cli", safetySuspended: false).owns(3800))
        XCTAssertFalse(FanBridge.State(command: "set 4100", owner: "app", safetySuspended: false).owns(3800))
        let fan = FanReading(id: 0, rpm: 3810, target: 3800, minimum: 2000, maximum: 6000, source: .manual)
        XCTAssertTrue(FanProbe.available([fan]).tracking(3800))
        XCTAssertFalse(FanProbe.available([fan]).tracking(3815))
        XCTAssertFalse(FanProbe.fanless.tracking(3800))
    }

    func testReadOnlyFanValuesRejectInvalidData() {
        XCTAssertEqual(FanSensor.decode(type: "fpe2", bytes: [0x2e, 0xe0]), 3000)
        XCTAssertEqual(FanSensor.decode(type: "ui8 ", bytes: [0]), 0)
        XCTAssertNil(FanSensor.decode(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]))
        XCTAssertNil(FanSensor.decode(type: "ui16", bytes: [255, 255]))
        XCTAssertNil(FanSensor.decode(type: "fpe2", bytes: []))
    }
}
