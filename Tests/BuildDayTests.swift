import Foundation
import XCTest
@testable import Qifu

final class BuildDayTests: XCTestCase {
    private func date(_ second: Double) -> Date { Date(timeIntervalSince1970: second) }

    private func build(_ start: Double, _ duration: Double = 10) -> BuildRecord {
        BuildRecord(id: URL(fileURLWithPath: "/demo/\(start).xcactivitylog"), project: "Demo", scheme: "Mac",
                    testing: false, date: date(start), duration: duration,
                    warnings: 0, errors: 0, failures: 0, status: "成功", configuration: "Debug")
    }

    private func point(_ second: Double, cpu: Double = 35, watts: Double? = 36, start: Bool = false) -> DayPoint {
        DayPoint(date: date(second), cpu: cpu, memoryGB: 12, beginsSampling: start, systemWatts: watts)
    }

    private func frame(_ second: Double) -> MachineSample {
        MachineSample(date: date(second), cpu: 40, systemCPU: 5,
                      memoryGB: 8, totalGB: 24, pressure: "正常", downMB: 0, upMB: 0, networkName: "en0",
                      battery: 80, powerWatts: nil, powerState: "电池供电", availableDiskGB: 80, thermal: "正常")
    }

    func testArchivedBuildClipsEdgesAndExcludesLaterPeaks() throws {
        let points = [point(0, cpu: 99), point(5), point(10, cpu: 84), point(15, cpu: 100)]
        let window = BuildWindow(build(3), points: points, history: [frame(3600), frame(3601)])
        XCTAssertTrue(window.fromDay)
        XCTAssertEqual(window.coverage, 1)
        XCTAssertEqual(window.peakCPU, 84)
        XCTAssertEqual(window.peakMemory, 12)
        XCTAssertEqual(try XCTUnwrap(window.wattHours), 0.1, accuracy: 0.00001)
        XCTAssertTrue(BuildWindow.canReview(window.record, points: points))
        XCTAssertFalse(BuildWindow.canReview(build(4, 3), points: points))
        XCTAssertFalse(BuildWindow.canReview(build(18), points: points))
    }

    func testNoEnergyOrComparisonAcrossGaps() {
        let full = BuildWindow(build(0), points: [point(0), point(5), point(10)], history: [])
        for gap in [[point(0), point(5), point(10, start: true)], [point(0), point(2), point(10)]] {
            let window = BuildWindow(build(0), points: gap, history: [])
            XCTAssertLessThan(window.coverage, 1)
            XCTAssertNil(window.wattHours)
            XCTAssertEqual(BuildDayMetric.cpu.change(window, from: full), "—")
            XCTAssertTrue(BuildDayMetric.memory.ranked([window]).isEmpty)
            XCTAssertEqual(BuildDayMetric.elapsed.ranked([window]).count, 1)
        }
        XCTAssertFalse(BuildWindow.canReview(build(0), points: [point(1), point(6, start: true)]))
        XCTAssertFalse(BuildWindow.canReview(build(0), points: [point(1), point(10)]))
        XCTAssertNil(BuildWindow(build(0), points: [point(0), point(5), point(10, watts: .nan)], history: []).wattHours)
    }

    func testUsesBetterCoverageOfRecentBufferAfterOptInOrClear() {
        let history = [frame(0), frame(5), frame(10)]
        for points in [[], [point(5), point(10)]] {
            let window = BuildWindow(build(0), points: points, history: history)
            XCTAssertFalse(window.fromDay)
            XCTAssertEqual(window.coverage, 1)
            XCTAssertEqual(window.peakCPU, 40)
        }
        let full = BuildWindow(build(0), points: [point(0), point(5), point(10)], history: history)
        XCTAssertTrue(full.fromDay)
        XCTAssertEqual(full.peakCPU, 35)
    }

    func testComparisonsUseAbsoluteTimeAndPercentagePoints() {
        let points = [point(0), point(5), point(10), point(20), point(25, cpu: 55), point(30), point(31)]
        let current = BuildWindow(build(20, 11), points: points, history: [])
        let prior = BuildWindow(build(0), points: points, history: [])
        XCTAssertEqual(BuildDayMetric.cpu.ranked([prior, current]).first?.id, current.id)
        XCTAssertEqual(BuildDayMetric.cpu.change(current, from: prior), "+20.0 个百分点")
        XCTAssertEqual(BuildDayMetric.elapsed.change(current, from: prior), "+1.0 秒")
        XCTAssertEqual(BuildDayMetric.memory.change(current, from: prior), "持平")
        XCTAssertEqual(BuildDayMetric.energy.change(current, from: prior), "+0.010 Wh")
    }
}
