import SwiftUI
import XCTest

@testable import Qifu

final class StatusReadoutsTests: XCTestCase {
    @MainActor func testOrderedChoicesSurviveRestartAndEnforceLimit() {
        let name = "QifuMenuTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let menu = MenuReadouts(defaults: defaults)
        XCTAssertTrue(menu.chosen.isEmpty)
        for metric in [MenuMetric.gpu, .download, .cpu, .ram] { menu.toggle(metric) }
        XCTAssertEqual(MenuReadouts(defaults: defaults).chosen, [.gpu, .download, .cpu])
        menu.toggle(.download)
        menu.toggle(.keys)
        XCTAssertEqual(MenuReadouts(defaults: defaults).chosen, [.gpu, .cpu, .keys])
        defaults.set(["bad", "ram", "ram", "cpu", "clicks", "battery"], forKey: "tray.readouts.v1")
        XCTAssertEqual(MenuReadouts(defaults: defaults).chosen, [.ram, .cpu, .clicks])
    }

    func testUnavailableUsageAndDailyClicks() {
        XCTAssertEqual(MenuMetric.keys.text(nil, usage: nil), "键 —")
        XCTAssertEqual(MenuMetric.clicks.text(nil, usage: nil), "点 —")
        let usage = UsageDay(date: Date(), keys: 19, left: 7, right: 2)
        XCTAssertEqual(MenuMetric.keys.text(nil, usage: usage), "键 19")
        XCTAssertEqual(MenuMetric.clicks.text(nil, usage: usage), "点 9")
    }

    func testPointerIncrementAndTemperatureValidation() {
        XCTAssertEqual(PointerDistance.length(3, -4), 5)
        XCTAssertEqual(PointerDistance.length(.nan, 4), 0)
        XCTAssertEqual(SensorSummary.mean([0, 40, 200, 44]), 42)
        XCTAssertNil(SensorSummary.mean([-1, 0, 200]))
    }

    func testHiddenDashboardUsesReducedRateWithReadouts() {
        var policy = SamplingPolicy(
            dashboardOpen: false, exposed: false, panelShown: false, expanded: false, recording: false, interval: 1)
        XCTAssertNil(policy.cadence)
        policy.menuStats = true
        XCTAssertEqual(policy.cadence, 3)
    }

    @MainActor func testPanelKeepsThreeOtherMetricsForAllChoices() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        for metric in Metric.allCases {
            model.choice = metric
            XCTAssertEqual(Set(model.panelMetrics).count, 3)
            XCTAssertFalse(model.panelMetrics.contains(metric))
        }
    }

    @MainActor func testAnimatedHardwareExitWhenCoreReadingsDisappear() async throws {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.windowVisible = false
        model.feature = .hardware
        let view = NSHostingView(rootView: Dashboard(model: model))
        let frame = CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.frame = frame
        var sample = MachineSample(
            date: Date(), cpu: 18, systemCPU: 2, memoryGB: 10, totalGB: 24, pressure: "正常",
            downMB: 0, upMB: 0, networkName: "测试", battery: 90, powerWatts: nil, powerState: "外接电源",
            availableDiskGB: 180, thermal: "正常")
        for count in [10, 4, 18] {
            model.feature = .hardware
            sample.hardware = HardwareReading(cores: Array(repeating: 25, count: count), coreTypes: ["E", "P"])
            model.accept(sample)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            model.select(.usage)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            sample.hardware = HardwareReading()
            model.accept(sample)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(235))
            XCTAssertTrue(model.latest?.hardware.cores.isEmpty == true)
            XCTAssertEqual(view.fittingSize, frame.size)
        }
    }
}
