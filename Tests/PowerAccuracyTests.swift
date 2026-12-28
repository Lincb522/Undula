import Foundation
import XCTest

@testable import Qifu

final class PowerAccuracyTests: XCTestCase {
    private let end = Date(timeIntervalSinceReferenceDate: 1000)

    private func sample(_ offset: Double, _ watts: Double?, restart: Bool = false) -> MachineSample {
        MachineSample(
            date: end.addingTimeInterval(offset), cpu: nil, systemCPU: nil,
            memoryGB: nil, totalGB: 16, pressure: "正常", downMB: nil, upMB: nil,
            networkName: "", battery: 80, powerWatts: nil, powerState: "外接电源",
            availableDiskGB: nil, thermal: "正常", powerDetails: PowerReading(systemWatts: watts),
            beginsSampling: restart)
    }

    func testPartialIntervalAtLeftBoundaryAndFutureValues() {
        let readings = [sample(-63, 20), sample(-58, 10), sample(-53, 12), sample(0, 12), sample(1, 90)]
        let trace = PowerTrace(history: readings, metric: .system, end: end, minutes: 1)
        XCTAssertEqual(trace.duration, 7)
        XCTAssertEqual(trace.energyWh ?? 0, (20 * 2 + 10 * 5) / 3600.0, accuracy: 1e-9)
        XCTAssertEqual(trace.peak, 20)
        XCTAssertEqual(trace.point(at: 0)?.value, 20)
        XCTAssertEqual(trace.point(at: 1)?.value, 12)
        XCTAssertNil(trace.point(at: 0.5))
    }

    func testRestartBreaksTheCurveEvenForBriefPauses() {
        let readings = [sample(-10, 20), sample(-5, 12, restart: true), sample(0, 18)]
        let trace = PowerTrace(history: readings, metric: .system, end: end, minutes: 1)
        XCTAssertEqual(trace.segments.count, 2)
        XCTAssertNil(trace.point(at: 0.25))
        XCTAssertEqual(trace.duration, 5)
        XCTAssertEqual(trace.average, 12)
        XCTAssertEqual(trace.energyWh ?? 0, 60 / 3600.0, accuracy: 1e-9)
    }

    func testBoundaryDoesNotInventMissingReadings() {
        let first = sample(-58, 10)
        for history in [
            [sample(-65, nil), first], [sample(-80, 20), first],
            [sample(-61, 20), sample(-58, nil)],
            [sample(-61, 20), sample(-58, 10, restart: true)],
        ] {
            let trace = PowerTrace(history: history, metric: .system, end: end, minutes: 1)
            XCTAssertNil(trace.energyWh)
            XCTAssertNil(trace.average)
            XCTAssertEqual(trace.span, 58)
            XCTAssertFalse(trace.segments.joined().contains { $0.value == 20 })
        }
    }
}
