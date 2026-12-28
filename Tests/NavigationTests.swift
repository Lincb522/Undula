import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class NavigationTests: XCTestCase {
    @MainActor func testAllNineNamesFitAtEveryZoomAndDoNotShiftOnSelection() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        XCTAssertEqual(Feature.allCases.map(\.title),
                       ["概览", "耗电", "任务管理", "Xcode", "清理", "风扇", "硬件", "键鼠", "工具"])
        XCTAssertEqual(Feature.allCases.map { $0.id + 1 }, Array(1...9))
        for content in [CGFloat(868), 984, 1252] {
            let slots = Feature.allCases.map { PagesBar.slot($0, availableWidth: content) }
            let measured = slots.reduce(0, +)
            XCTAssertLessThanOrEqual(measured, content - 405)
            var first: CGSize?
            for feature in Feature.allCases {
                let longest = NSHostingView(rootView: Text(feature.title).font(.system(size: 13.5, weight: .bold)).fixedSize())
                XCTAssertLessThanOrEqual(longest.fittingSize.width + 10, slots[feature.id])
                model.feature = feature
                let bar = NSHostingView(rootView: PagesBar(model: model, availableWidth: content))
                bar.layoutSubtreeIfNeeded()
                if let first { XCTAssertEqual(bar.fittingSize, first) } else { first = bar.fittingSize }
                // An offscreen host rounds its fitting size up to a whole point.
                XCTAssertEqual(bar.fittingSize.width, measured.rounded(.up), accuracy: 0.5)
                XCTAssertEqual(bar.fittingSize.height, 40, accuracy: 0.5)
            }
        }
    }

    @MainActor func testRecordingAndSettingsKeepNavigationWidth() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let idle = NSHostingView(rootView: DashboardToolbar(model: model)).fittingSize
        model.recorder.begin(minutes: 60, live: false)
        XCTAssertEqual(model.remaining, "60:00")
        for presentation in [Monitor.Presentation.page, .insights, .settings, .guide] {
            model.presentation = presentation
            let toolbar = NSHostingView(rootView: DashboardToolbar(model: model))
            XCTAssertEqual(toolbar.fittingSize, idle)
            let bar = NSHostingView(rootView: PagesBar(model: model, availableWidth: 868))
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.fittingSize, CGSize(width: 456, height: 40))
        }
    }
}
