import XCTest
@testable import Qifu

final class DischargeTests: XCTestCase {
    private func point(_ second: Double, _ level: Double?, watts: Double? = 8,
                       onBattery: Bool = true, start: Bool = false) -> DayPoint {
        DayPoint(date: Date(timeIntervalSince1970: second), battery: level, onBattery: onBattery,
                 beginsSampling: start, powerWatts: watts)
    }

    func testBreakOnACMissingBatteryRebaseAndSleep() {
        let rows = [
            point(0, 80), point(5, 80), point(8, 80, onBattery: false),
            point(10, 80), point(15, 79), point(16, nil),
            point(17, 79), point(20, 79), point(22, 78, start: true), point(26, 77),
            point(4000, 74), point(4005, 74), point(4006, .nan),
            point(4007, 72), point(4008, 101), point(4009, 70)
        ]
        let runs = DischargeSpan.collect(rows)
        XCTAssertEqual(runs.map { $0.id.timeIntervalSince1970 }, [4000, 22, 17, 10, 0])
        XCTAssertEqual(runs.map { $0.whole.seconds }, [5, 4, 3, 5, 5])
        XCTAssertTrue(runs.allSatisfy { $0.fastest == nil })
        XCTAssertTrue(DischargeSpan.collect([point(1, 80)]).isEmpty)
        XCTAssertTrue(DischargeSpan.collect([point(1, 80), point(2, 80, onBattery: false)]).isEmpty)
    }

    func testRollingWindowFindsSteepSectionAcrossClockBoundaries() throws {
        let data: [DayPoint] = stride(from: 0, through: 2700, by: 5).map { (t: Int) -> DayPoint in
            let level: Double
            switch t {
            case ..<905: level = 80
            case ..<1350: level = 79
            case ..<1800: level = 77
            default: level = 74
            }
            return point(Double(t + 121), level)
        }
        let span = try XCTUnwrap(DischargeSpan.collect(data).first)
        let fastest = try XCTUnwrap(span.fastest)
        XCTAssertEqual(fastest.range.lowerBound.timeIntervalSince1970, 1021)
        XCTAssertEqual(fastest.range.upperBound.timeIntervalSince1970, 1921)
        XCTAssertEqual(fastest.seconds, 900)
        XCTAssertEqual(fastest.drop, 6)
        XCTAssertEqual(span.steps.map(\.level), [80, 79, 77, 74])
        XCTAssertEqual(span.whole.seconds, 2700)
    }

    func testNoPeakFromShortMinorOrInterruptedDrops() throws {
        var data = stride(from: 0, through: 895, by: 5).map { t in
            point(Double(t), t < 345 ? 80 : 76)
        }
        XCTAssertNil(try XCTUnwrap(DischargeSpan.collect(data).first).fastest)
        data.append(point(900, 79))
        XCTAssertNil(try XCTUnwrap(DischargeSpan.collect(data).first).fastest)
        data.append(point(905, 75, start: true))
        data.append(point(910, 71))
        let runs = DischargeSpan.collect(data)
        XCTAssertEqual(runs.count, 2)
        XCTAssertTrue(runs.allSatisfy { $0.fastest == nil })
    }

    func testWeightedPowerRequiresFullCoverage() throws {
        var data = [point(0, 80, watts: 4), point(2, 80, watts: 8), point(7, 79, watts: 12)]
        let span = try XCTUnwrap(DischargeSpan.collect(data).first)
        XCTAssertEqual(try XCTUnwrap(span.watts), 62.0 / 7, accuracy: 0.0001)
        data.append(point(8, 79, watts: nil))
        XCTAssertNil(try XCTUnwrap(DischargeSpan.collect(data).first).watts)
    }
}
