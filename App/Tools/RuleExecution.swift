import Foundation
import Observation

extension RuleMetric {
    func text(_ value: Double) -> String {
        Self.number(value) + (unit == "%" ? "" : " ") + unit
    }

    static func number(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: "\\.?0+$", with: "", options: .regularExpression)
    }
}

extension AutomationRule {
    static func example(_ metric: RuleMetric = .cpu) -> Self {
        let action: RuleAction
        switch metric {
        case .cpu: action = .timeline
        case .memory: action = .tasks
        case .write: action = .writes
        case .watts: action = .power
        default: action = .notify
        }
        let immediate = metric == .battery || metric == .disk
        return Self(metric: metric, above: !immediate, threshold: metric == .write ? 50 : metric.suggested,
                    hold: immediate ? 0 : 30, cooldown: 300, action: action)
    }
    var condition: String { metric.title + (above ? " ≥ " : " ≤ ") + metric.text(threshold) }

    static func duration(_ seconds: Int) -> String {
        switch seconds {
        case 0: "立即"
        case 1..<60: "\(seconds) 秒"
        case 60..<3600: "\(seconds / 60) 分钟"
        default: "\(seconds / 3600) 小时"
        }
    }
    var intervalText: String { hold == 0 ? "立即" : "持续 " + Self.duration(hold) }
}

struct RuleReceipt: Identifiable {
    enum Outcome: String {
        case notified = "已提醒"
        case opened = "已打开"
        case started = "已启动"
        case existing = "追踪已在运行"
        case protected = "保留上次追踪"
        case busy = "当前页面忙，仅提醒"
        case another = "已打开其他页面"
        case missing = "时间轴已关闭"
    }
    let event: RuleFire
    let outcome: Outcome
    var id: UUID { event.id }
}

@MainActor @Observable final class AutomationDesk {
    let engine = AutomationCenter()
    var draft: AutomationRule? {
        didSet {
            guard let oldValue, let draft,
                  oldValue.id == draft.id, oldValue.metric == draft.metric,
                  oldValue.above == draft.above, oldValue.threshold == draft.threshold,
                  oldValue.hold == draft.hold, oldValue.cooldown == draft.cooldown else {
                clearTrial()
                return
            }
        }
    }
    var historyVisible = false
    private(set) var receipts: [RuleReceipt] = []
    // Keep just the summary while visiting a hit on the timeline. Never retain its samples.
    private var trial: (report: RuleBacktest, generation: Int)?

    func remember(_ report: RuleBacktest, for rule: AutomationRule, generation: Int) {
        guard draft == rule else { return }
        trial = (report, generation)
    }

    func clearTrial() { trial = nil }

    func result(in log: DayLog) -> RuleBacktest? {
        guard let trial, log.enabled, trial.generation == log.generation else { return nil }
        if let last = trial.report.last, last < (log.points.first?.date ?? .distantFuture) { return nil }
        return trial.report
    }

    func append(_ batch: [RuleReceipt]) {
        guard !batch.isEmpty else { return }
        receipts.insert(contentsOf: batch, at: 0)
        if receipts.count > 80 { receipts.removeLast(receipts.count - 80) }
    }
    func clearHistory() { receipts.removeAll() }

    func begin(_ rule: AutomationRule) {
        historyVisible = false
        draft = rule
    }
}

extension Monitor {
    var rulePreviewNeedsHardware: Bool {
        showingContent && feature == .tools && toolTab == .automation
            && windowVisible && automation.draft?.metric == .write
    }

    func focusRecording(_ date: Date) {
        openDay(range: date.addingTimeInterval(-60)...date.addingTimeInterval(60), focus: date)
    }

    /// A sampler tick can produce many matches, but it should never race through several windows.
    @discardableResult
    func executeRules(_ fires: [RuleFire], canNavigate: Bool) -> [RuleReceipt] {
        guard !fires.isEmpty else { return [] }
        let busy = !canNavigate || guideVisible || showOptions || showRecord || inspecting ||
            (showingContent && feature == .tools && toolTab == .automation && automation.draft != nil)
        var navigated = false
        var batch = [RuleReceipt]()
        for fire in fires {
            let outcome: RuleReceipt.Outcome
            switch fire.rule.action {
            case .notify: outcome = .notified
            case .writes:
                if writeTracker.isRunning { outcome = .existing }
                else if !writeTracker.canAutoStart { outcome = .protected }
                else {
                    writeTracker.start()
                    outcome = .started
                }
            case .timeline where !dayLog.enabled: outcome = .missing
            case .timeline, .power, .tasks:
                if busy { outcome = .busy }
                else if navigated { outcome = .another }
                else {
                    switch fire.rule.action {
                    case .timeline: focusRecording(fire.date)
                    case .tasks: select(.tasks)
                    default: select(.power)
                    }
                    outcome = .opened
                    navigated = true
                }
            }
            batch.append(RuleReceipt(event: fire, outcome: outcome))
        }
        automation.append(batch)
        return batch
    }
}
