import SwiftUI

struct RuleEditor: View {
    let model: Monitor
    @State private var rule: AutomationRule
    @State private var input: String
    @State private var error: String?
    private var result: RuleBacktest? { model.automation.result(in: model.dayLog) }
    @State private var request: UUID?
    @FocusState private var typing: Bool

    init(model: Monitor, original: AutomationRule) {
        self.model = model
        _rule = State(initialValue: original)
        _input = State(initialValue: RuleMetric.number(original.threshold))
    }

    private var engine: AutomationCenter { model.automation.engine }
    private var existing: Bool { engine.rules.contains { $0.id == rule.id } }
    private var threshold: Double? { Self.parse(input, metric: rule.metric) }
    private var canReplay: Bool {
        rule.metric != .disk && rule.metric != .write && model.dayLog.enabled
    }

    static func parse(_ value: String, metric: RuleMetric) -> Double? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= 2, pieces.count == 1 || pieces[1].count <= 2,
              text.allSatisfy({ $0.isNumber || $0 == "." }),
              let amount = Double(text), metric.limits.contains(amount) else { return nil }
        return amount
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 11) {
                Text(existing ? "编辑规则" : "新建规则").font(.system(size: 19, weight: .bold))
                if engine.paused {
                    Text("自动化已暂停").foregroundStyle(Color.subtle)
                }
                Spacer()
                if let error { Text(error).fontWeight(.medium) }
                Button("取消") { model.automation.draft = nil }
                    .keyboardShortcut(.cancelAction).padding(.horizontal, 12).frame(height: 34)
                Button {
                    guard let threshold else { return }
                    var saved = rule
                    saved.threshold = threshold
                    if engine.save(saved) {
                        model.automation.draft = nil
                    } else {
                        error = "无法保存，请检查规则数量和数值"
                    }
                } label: {
                    Text(rule.enabled && !engine.paused ? "保存并启用" : "保存规则")
                        .fontWeight(.semibold).padding(.horizontal, 17).frame(height: 34)
                        .background(Color.onSurface, in: .rect(cornerRadius: 11)).foregroundStyle(.white)
                }.disabled(threshold == nil).opacity(threshold == nil ? 0.38 : 1)
            }.frame(height: 35)
            HStack(spacing: 28) {
                preview.frame(width: 338)
                form
            }.frame(height: 286)
        }
        .onChange(of: rule) {
            guard model.automation.draft?.id == rule.id else { return }
            model.automation.draft = rule
            request = nil
            error = nil
        }
        .onChange(of: input) {
            if let threshold { rule.threshold = threshold }
            else { model.automation.clearTrial() }
            request = nil
        }
        .task(id: request) {
            guard let request, let threshold, canReplay else { return }
            var copy = rule
            copy.threshold = threshold
            let generation = model.dayLog.generation
            let points = model.dayLog.points
            let worker = Task.detached(priority: .userInitiated) {
                AutomationCenter.backtest(copy, points: points)
            }
            let report = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.request == request else { return }
            self.request = nil
            guard let report, generation == model.dayLog.generation else { return }
            model.automation.remember(report, for: copy, generation: generation)
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            HStack {
                Text("触发条件").fontWeight(.semibold).frame(width: 58, alignment: .leading)
                choice(rule.metric.title, icon: rule.metric.symbol) {
                    ForEach(RuleMetric.allCases, id: \.self) { metric in
                        Button {
                            if metric != rule.metric {
                                rule.metric = metric
                                rule.threshold = metric.suggested
                                rule.above = metric != .battery && metric != .disk
                                input = RuleMetric.number(metric.suggested)
                            }
                        } label: { Label(metric.title, systemImage: metric.symbol) }
                    }
                }
                Spacer()
                HStack(spacing: 3) {
                    ForEach([true, false], id: \.self) { above in
                        Button { rule.above = above } label: {
                            Text(above ? "≥" : "≤").font(.system(size: 15, weight: .bold))
                                .frame(width: 32, height: 32)
                                .background(rule.above == above ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 9))
                        }.accessibilityLabel(above ? "大于等于" : "小于等于")
                            .accessibilityAddTraits(rule.above == above ? .isSelected : [])
                    }
                }
                HStack(spacing: 6) {
                    TextField("数值", text: $input).focused($typing).textFieldStyle(.plain)
                        .font(.value(14)).monospacedDigit().multilineTextAlignment(.trailing)
                        .accessibilityLabel("触发阈值").onSubmit { typing = false }
                    Text(rule.metric.unit).fontWeight(.medium).foregroundStyle(Color.subtle).fixedSize()
                }.padding(.horizontal, 10).frame(width: 125, height: 34)
                    .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(typing ? Color.sunny : .clear, lineWidth: 2))
            }
            separator
            HStack {
                Text("持续时间").fontWeight(.semibold)
                Spacer()
                choice(rule.hold == 0 ? "立即触发" : AutomationRule.duration(rule.hold), icon: "timer") {
                    ForEach(AutomationRule.holds, id: \.self) { hold in
                        Button(hold == 0 ? "立即触发" : AutomationRule.duration(hold)) { rule.hold = hold }
                    }
                }
            }
            separator
            HStack {
                Text("执行").fontWeight(.semibold)
                Spacer()
                choice(rule.action.title, icon: rule.action.symbol) {
                    ForEach(RuleAction.allCases, id: \.self) { action in
                        Button { rule.action = action } label: { Label(action.title, systemImage: action.symbol) }
                    }
                }
            }
            separator
            HStack {
                Text("最短触发间隔").fontWeight(.semibold)
                Spacer()
                choice(rule.cooldown == 0 ? "不限制" : AutomationRule.duration(rule.cooldown), icon: "clock") {
                    ForEach(AutomationRule.cooldowns, id: \.self) { interval in
                        Button(interval == 0 ? "不限制" : AutomationRule.duration(interval)) { rule.cooldown = interval }
                    }
                }
            }
            separator
            HStack {
                Text("启用规则").fontWeight(.semibold)
                Spacer()
                if rule.action == .writes {
                    Text("最多追踪 1 小时").foregroundStyle(Color.subtle)
                } else if rule.action == .timeline && !model.dayLog.enabled {
                    Text("时间轴已关闭，仅提醒").foregroundStyle(Color.subtle)
                }
                Toggle("启用规则", isOn: $rule.enabled).toggleStyle(UndulaSwitch())
            }
        }
    }

    private func choice<Items: View>(_ title: String, icon: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            Label(title, systemImage: icon)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 10).frame(height: 34)
        .background(Color.canvasBase, in: .rect(cornerRadius: 11))
    }

    private var separator: some View {
        Group {
            Spacer(minLength: 2)
            Color.separatorLine.frame(height: 1)
            Spacer(minLength: 2)
        }
    }

    private var preview: some View {
        let current = model.latest.flatMap { rule.metric.value($0) }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(rule.metric.title, systemImage: rule.metric.symbol).fontWeight(.semibold)
                Spacer()
                Text("实时").foregroundStyle(Color.subtle).font(.system(size: 12))
            }
            Text(current.map(rule.metric.text) ?? "—").font(.value(25)).monospacedDigit()
            RulePlot(history: model.history, metric: rule.metric, above: rule.above, threshold: threshold)
                .frame(height: 69)
            if let threshold {
                HStack(spacing: 6) {
                    Circle().fill(Color.sunny).frame(width: 9, height: 9)
                    Text((rule.above ? "达到 " : "不高于 ") + rule.metric.text(threshold))
                        .font(.system(size: 12, weight: .medium)).fixedSize()
                    Spacer()
                    Text("最近 1 分钟").foregroundStyle(Color.subtle).font(.system(size: 12))
                }
            } else {
                Text("请输入 0 至 " + RuleMetric.number(rule.metric.limits.upperBound) + "，最多两位小数")
                    .font(.system(size: 12, weight: .semibold))
            }
            Spacer(minLength: 0)
            if canReplay {
                HStack(spacing: 8) {
                    Button {
                        request = UUID()
                    } label: {
                        Label(result == nil ? "历史试算" : "重新试算", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                            .padding(.horizontal, 12).frame(height: 35).background(.white, in: .rect(cornerRadius: 12))
                    }.disabled(threshold == nil || request != nil || model.dayLog.loading)
                    Spacer(minLength: 2)
                    if let result {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(result.readings == 0 ? "暂无读数" : "会触发 \(result.count) 次").fontWeight(.semibold)
                            if let last = result.last {
                                Button { model.focusRecording(last) } label: {
                                    Text("最近 " + ChargeClock.time(last) + "  ↗").monospacedDigit()
                                }.help("查看这次命中时的整机读数")
                            } else {
                                Text("过去 24 小时").foregroundStyle(Color.subtle)
                            }
                        }.font(.system(size: 12)).fixedSize()
                    } else {
                        Text(model.dayLog.loading ? "读取时间轴中" : "按最近 24 小时的读数")
                            .foregroundStyle(Color.subtle).font(.system(size: 12)).fixedSize()
                    }
                }.frame(height: 38)
            } else {
                Text(model.dayLog.enabled ? "时间轴未保存这个指标，无法试算。" : "开启时间轴后可用历史读数试算。")
                    .font(.system(size: 12.5)).foregroundStyle(Color.subtle).frame(height: 38)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvasBase, in: .rect(cornerRadius: 21))
    }
}

private struct RulePlot: View {
    let history: [MachineSample]
    let metric: RuleMetric
    let above: Bool
    let threshold: Double?
    var body: some View {
        Canvas { ctx, size in
            guard let end = history.last?.date else { return }
            let rows = history.suffix(72).filter { end.timeIntervalSince($0.date) <= 60 }
            let ceiling = max(0.1, threshold ?? 0, rows.compactMap(metric.value).max() ?? 0) * 1.08
            func y(_ v: Double) -> Double { 3 + (size.height - 6) * (1 - min(1, v / ceiling)) }
            var previous: Date?
            var path = Path()
            for row in rows {
                guard let v = metric.value(row) else { previous = nil; continue }
                let x = size.width * (1 - end.timeIntervalSince(row.date) / 60)
                let location = CGPoint(x: x, y: y(v))
                if row.beginsSampling || row.date.timeIntervalSince(previous ?? .distantPast) > 7.5 {
                    path.move(to: location)
                } else { path.addLine(to: location) }
                previous = row.date
            }
            if let threshold {
                let line = y(threshold)
                let band = CGRect(x: 0, y: above ? 0 : line, width: size.width, height: above ? line : size.height - line)
                ctx.fill(Path(roundedRect: band, cornerRadius: 4), with: .color(Color.sunny.opacity(0.38)))
                var guide = Path()
                guide.move(to: .init(x: 0, y: line))
                guide.addLine(to: .init(x: size.width, y: line))
                ctx.stroke(guide, with: .color(Color.goldLine), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
            ctx.stroke(path, with: .color(.onSurface), style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}
