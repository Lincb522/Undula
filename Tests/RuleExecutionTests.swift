import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class RuleExecutionTests: XCTestCase {
    private func fire(_ action: RuleAction, time: TimeInterval = 0) -> RuleFire {
        var rule = AutomationRule.example(.cpu)
        rule.action = action
        rule.enabled = true
        return RuleFire(date: Date(timeIntervalSince1970: 1_800_000_000 + time), rule: rule, value: 91)
    }

    @MainActor func testSimultaneousMatchesOpenOneDestinationAndKeepAllResults() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let events = [fire(.notify), fire(.tasks), fire(.power), fire(.timeline)]
        let results = model.executeRules(events, canNavigate: true)
        XCTAssertEqual(results.map(\.outcome), [.notified, .opened, .another, .another])
        XCTAssertEqual(model.automation.receipts.map(\.id), events.map(\.id))
        XCTAssertEqual(model.feature, .tasks)
        XCTAssertFalse(model.showInsights)
        XCTAssertEqual(model.executeRules([fire(.power)], canNavigate: false).first?.outcome, .busy)
        XCTAssertEqual(model.feature, .tasks)
    }

    @MainActor func testDoesNotAbandonDraftOrStartUnrequestedTracking() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.openTool(.automation)
        model.automation.begin(.example(.write))
        let result = model.executeRules([fire(.power)], canNavigate: true)
        XCTAssertEqual(result.first?.outcome, .busy)
        XCTAssertEqual(model.feature, .tools)
        XCTAssertEqual(model.automation.draft?.metric, .write)
        XCTAssertNil(model.writeTracker.startedAt)
        model.automation.draft = nil
        model.writeTracker.ingest(.init(date: Date(), usedBytes: nil, readings: [:]))
        let start = model.writeTracker.startedAt
        XCTAssertEqual(model.executeRules([fire(.writes)], canNavigate: true).first?.outcome, .protected)
        XCTAssertEqual(model.writeTracker.startedAt, start)
        XCTAssertFalse(model.writeTracker.isRunning)
    }

    @MainActor func testTimelineUsesActualTriggerAndHonorsOptOut() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.dayLog.setEnabled(false)
        let event = fire(.timeline)
        XCTAssertEqual(model.executeRules([event], canNavigate: true).first?.outcome, .missing)
        XCTAssertFalse(model.showInsights)
        model.dayLog.setEnabled(true)
        model.dayLog.add(DayPoint(date: event.date, cpu: event.value))
        XCTAssertEqual(model.executeRules([event], canNavigate: true).first?.outcome, .opened)
        XCTAssertEqual(model.insightTab, .day)
        XCTAssertEqual(model.dayFocus, event.date)
        XCTAssertEqual(model.dayRange?.lowerBound, event.date.addingTimeInterval(-60))
        XCTAssertEqual(model.dayRange?.upperBound, event.date.addingTimeInterval(60))
    }

    @MainActor func testHistoryRetentionLeavesConfigurationAlone() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let rule = AutomationRule.example(.battery)
        XCTAssertFalse(rule.enabled)
        XCTAssertTrue(model.automation.engine.save(rule))
        for i in 0..<88 { model.executeRules([fire(.notify, time: Double(i))], canNavigate: false) }
        XCTAssertEqual(model.automation.receipts.count, 80)
        XCTAssertEqual(model.automation.receipts.first?.event.date, fire(.notify, time: 87).date)
        model.automation.clearHistory()
        XCTAssertTrue(model.automation.receipts.isEmpty)
        XCTAssertEqual(model.automation.engine.rules, [rule])
    }

    @MainActor func testTrialSurvivesTimelineButNotNewThresholdClearingOrCancel() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let desk = model.automation, log = model.dayLog
        let date = Date(), rule = AutomationRule.example()
        let report = RuleBacktest(count: 1, last: date, readings: 31)
        log.add(DayPoint(date: date, cpu: 89))
        desk.begin(rule)
        desk.remember(report, for: rule, generation: log.generation)
        model.focusRecording(date)
        model.openTool(.automation)
        XCTAssertEqual(desk.result(in: log)?.last, date)
        desk.draft?.enabled = true
        XCTAssertEqual(desk.result(in: log)?.count, 1)
        XCTAssertTrue(desk.engine.rules.isEmpty)
        desk.draft?.threshold = 25
        desk.remember(report, for: rule, generation: log.generation)
        XCTAssertNil(desk.result(in: log))
        desk.begin(rule)
        desk.remember(report, for: rule, generation: log.generation)
        log.clear()
        log.add(DayPoint(date: date, cpu: 85))
        XCTAssertNil(desk.result(in: log))
        desk.remember(report, for: rule, generation: log.generation)
        desk.draft = nil
        XCTAssertNil(desk.result(in: log))
    }

    @MainActor func testEditorLimitAndDecimalValidation() {
        for bad in ["", "-", "-2", "101", "NaN", "0.010", "1...2", "1e2", "inf"] {
            XCTAssertNil(RuleEditor.parse(bad, metric: .cpu), bad)
        }
        XCTAssertEqual(RuleEditor.parse("80,75", metric: .cpu), 80.75)
        XCTAssertEqual(RuleEditor.parse(" 0.01 ", metric: .write), 0.01)
        XCTAssertEqual(RuleMetric.number(100), "100")
        XCTAssertEqual(RuleMetric.number(0), "0")
        XCTAssertEqual(RuleMetric.number(0.25), "0.25")
    }
}
