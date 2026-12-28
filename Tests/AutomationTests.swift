import Foundation
import XCTest
@testable import Qifu

final class AutomationTests: XCTestCase {
    private func point(_ second: Double, _ cpu: Double? = 80, reset: Bool = false) -> MachineSample {
        var power = PowerReading()
        power.systemWatts = 44
        var hardware = HardwareReading()
        hardware.writeMB = 101
        return MachineSample(date: Date(timeIntervalSince1970: second), cpu: cpu, systemCPU: nil,
                             memoryGB: 12, totalGB: 24, pressure: "正常", downMB: 20, upMB: 11,
                             networkName: "en0", battery: 65, powerWatts: 14, powerState: "电池供电",
                             availableDiskGB: 120, thermal: "正常", powerDetails: power,
                             hardware: hardware, beginsSampling: reset)
    }

    private func rule(hold: Int = 0, cooldown: Int = 0) -> AutomationRule {
        AutomationRule(metric: .cpu, above: true, threshold: 80, hold: hold, cooldown: cooldown,
                       action: .notify, enabled: true)
    }

    func testUsesWholeMachineMetricsAndRejectsInvalidReadings() {
        let sample = point(1)
        XCTAssertEqual(RuleMetric.allCases.map { $0.value(sample) }, [80, 12, 20, 11, 65, 44, 120, 101])
        for metric in RuleMetric.allCases {
            XCTAssertTrue(metric.limits.contains(metric.suggested))
            XCTAssertFalse(metric.title.isEmpty || metric.unit.isEmpty || metric.symbol.isEmpty)
        }
        for value in [Double.infinity, -.infinity, .nan, -1, 101] {
            XCTAssertNil(RuleMetric.cpu.value(point(2, value)))
        }
        var missing = sample
        missing.hardware.writeMB = nil
        missing.powerDetails.systemWatts = nil
        XCTAssertNil(RuleMetric.write.value(missing))
        XCTAssertNil(RuleMetric.watts.value(missing))
    }

    @MainActor func testSustainedMatchFiresOnceAndNoiseCannotRearmIt() throws {
        let center = AutomationCenter()
        let high = rule(hold: 5)
        XCTAssertTrue(center.save(high))
        XCTAssertTrue(center.accept(point(0)).isEmpty)
        XCTAssertTrue(center.accept(point(2, 88)).isEmpty)
        XCTAssertEqual(try XCTUnwrap(center.progress(high.id)), 0.4, accuracy: 0.00001)
        let event = try XCTUnwrap(center.accept(point(5, 93)).first)
        XCTAssertEqual(event.date, point(5).date)
        XCTAssertEqual(event.rule, high)
        XCTAssertEqual(event.value, 93)
        for sample in [point(11), point(15, nil), point(26, reset: true), point(31, 79.99), point(32), point(38)] {
            XCTAssertTrue(center.accept(sample).isEmpty)
        }
        XCTAssertNil(center.progress(high.id))
        XCTAssertTrue(center.accept(point(40, 77)).isEmpty)
        XCTAssertTrue(center.accept(point(41)).isEmpty)
        let next = try XCTUnwrap(center.accept(point(46)).first)
        XCTAssertNotEqual(event.id, next.id)
    }

    @MainActor func testIncompleteIntervalsNeverAccumulateAcrossInterruptions() {
        let center = AutomationCenter()
        let high = rule(hold: 5)
        center.save(high)
        for sample in [point(0), point(4), point(5, nil), point(8), point(12, reset: true),
                       point(15), point(25), point(24), point(28), point(29, 79.99), point(30)] {
            XCTAssertTrue(center.accept(sample).isEmpty)
        }
        center.resetContinuity()
        XCTAssertNil(center.progress(high.id))
        XCTAssertTrue(center.accept(point(35)).isEmpty)
        center.paused = true
        XCTAssertTrue(center.accept(point(40)).isEmpty)
        XCTAssertNil(center.progress(high.id))
        center.paused = false
        XCTAssertTrue(center.accept(point(41)).isEmpty)
        XCTAssertEqual(center.accept(point(46)).count, 1)
    }

    @MainActor func testBelowRuleStillNeedsRecoveryAfterSleepAndCooldown() {
        let center = AutomationCenter()
        var low = rule(cooldown: 60)
        low.above = false
        low.threshold = 10
        center.save(low)
        XCTAssertTrue(center.accept(point(0, nil)).isEmpty)
        XCTAssertTrue(center.accept(point(1, .nan)).isEmpty)
        XCTAssertEqual(center.accept(point(2, 10)).count, 1)
        XCTAssertTrue(center.accept(point(65, 3, reset: true)).isEmpty)
        XCTAssertTrue(center.accept(point(67, 10.1)).isEmpty)
        XCTAssertTrue(center.accept(point(68, 9)).isEmpty)
        XCTAssertTrue(center.accept(point(69, 11)).isEmpty)
        XCTAssertEqual(center.accept(point(70, 0)).count, 1)
        XCTAssertTrue(center.accept(point(73, 20)).isEmpty)
        XCTAssertTrue(center.accept(point(129, 2)).isEmpty)
        XCTAssertNil(center.progress(low.id))
        XCTAssertEqual(center.accept(point(130, 1)).count, 1)
    }

    @MainActor func testClockRollbackKeepsOnlyRemainingCooldown() {
        let center = AutomationCenter()
        center.save(rule(cooldown: 60))
        XCTAssertEqual(center.accept(point(3600)).count, 1)
        XCTAssertTrue(center.accept(point(3605, 20)).isEmpty)
        XCTAssertTrue(center.accept(point(0)).isEmpty)
        XCTAssertTrue(center.accept(point(54)).isEmpty)
        XCTAssertEqual(center.accept(point(55)).count, 1)
    }

    @MainActor func testEditingOneRuleLeavesOtherHoldsAndOrderIntact() {
        let center = AutomationCenter()
        let first = rule(hold: 5)
        var second = rule(hold: 5)
        center.save(first)
        center.save(second)
        XCTAssertTrue(center.accept(point(0)).isEmpty)
        center.save(first)
        second.action = .timeline
        center.save(second)
        XCTAssertEqual(center.accept(point(5)).map(\.rule), [first])
        XCTAssertEqual(center.accept(point(10)).map(\.rule), [second])
        XCTAssertTrue(center.accept(point(11, 2)).isEmpty)
        XCTAssertTrue(center.accept(point(12)).isEmpty)
        XCTAssertEqual(center.accept(point(17)).map(\.rule), [first, second])
        center.remove(first.id)
        XCTAssertEqual(center.rules, [second])
    }

    @MainActor func testMonitorOnlyNeededWhenEnabledAndWriteRequiresHardware() {
        let center = AutomationCenter()
        XCTAssertFalse(center.needsSamples || center.needsHardware)
        var writing = AutomationRule(metric: .write, above: true, threshold: 100, hold: 0,
                                     cooldown: 0, action: .writes)
        center.save(writing)
        XCTAssertFalse(center.needsSamples || center.needsHardware)
        center.save(rule())
        XCTAssertTrue(center.needsSamples)
        XCTAssertFalse(center.needsHardware)
        writing.enabled = true
        center.save(writing)
        XCTAssertTrue(center.needsHardware)
        center.paused = true
        XCTAssertFalse(center.needsSamples || center.needsHardware)
        center.paused = false
        XCTAssertEqual(center.accept(point(1, nil)).map(\.rule), [writing])
        center.remove(writing.id)
        XCTAssertFalse(center.needsHardware)
    }

    @MainActor func testRulesPersistOnlyInConnectedSuiteAndLimitAppliesOnInsert() throws {
        let name = "Undula.AutomationTests." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let center = AutomationCenter()
        center.connect(store)
        XCTAssertFalse(center.save(rule(hold: -1)))
        XCTAssertFalse(center.save(rule(cooldown: 10)))
        var invalid = rule()
        for threshold in [Double.nan, .infinity, -1, 100.1] {
            invalid.threshold = threshold
            XCTAssertFalse(center.save(invalid))
        }
        for _ in 0..<24 { XCTAssertTrue(center.save(rule())) }
        XCTAssertFalse(center.save(rule()))
        var first = try XCTUnwrap(center.rules.first)
        first.enabled = false
        XCTAssertTrue(center.save(first))
        center.paused = true
        let second = AutomationCenter()
        XCTAssertTrue(second.rules.isEmpty)
        second.connect(store)
        XCTAssertEqual(second.rules, center.rules)
        XCTAssertTrue(second.paused)
        second.remove(first.id)
        second.paused = false
        center.connect(store)
        XCTAssertEqual(center.rules.count, 23)
        XCTAssertFalse(center.paused)
    }

    @MainActor func testBacktestUsesLiveSemanticsButDoesNotArmDraftOrDisturbHolds() throws {
        let center = AutomationCenter()
        let live = rule(hold: 5)
        center.save(live)
        XCTAssertTrue(center.accept(point(0)).isEmpty)
        XCTAssertTrue(center.accept(point(2)).isEmpty)
        let samples = [
            point(100), point(105, reset: true), point(110), point(115), point(120, 50),
            point(125), point(130, nil), point(135), point(140), point(145, 20),
            point(150), point(160)
        ]
        var draft = live
        draft.enabled = false
        draft.action = .writes
        let points = samples.map { DayPoint($0, signal: nil) }
        let result = try XCTUnwrap(AutomationCenter.backtest(draft, points: points))
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.last, point(140).date)
        XCTAssertEqual(result.readings, samples.count - 1)
        XCTAssertEqual(center.rules, [live])
        XCTAssertEqual(try XCTUnwrap(center.progress(live.id)), 0.4, accuracy: 0.00001)
        XCTAssertEqual(center.accept(point(5)).count, 1)
        let reference = AutomationCenter()
        reference.save(live)
        let matches = samples.flatMap { reference.accept($0) }
        XCTAssertEqual(result.count, matches.count)
        XCTAssertEqual(result.last, matches.last?.date)
        draft.cooldown = 60
        XCTAssertEqual(AutomationCenter.backtest(draft, points: points)?.count, 1)
    }

    func testBacktestSkipsUnavailableMetricsAndMissingOrInvalidReadings() throws {
        var draft = rule()
        draft.above = false
        let missing = [DayPoint(date: point(1).date), DayPoint(date: point(2).date, cpu: .nan)]
        let result = try XCTUnwrap(AutomationCenter.backtest(draft, points: missing))
        XCTAssertEqual(result.readings, 0)
        XCTAssertEqual(result.count, 0)
        XCTAssertNil(result.last)
        let data = [DayPoint(point(1), signal: nil)]
        for metric in RuleMetric.allCases {
            draft.metric = metric
            draft.threshold = try XCTUnwrap(metric.value(point(1)))
            let test = AutomationCenter.backtest(draft, points: data)
            if metric == .disk || metric == .write { XCTAssertNil(test) }
            else { XCTAssertEqual(test?.count, 1) }
        }
    }
}
