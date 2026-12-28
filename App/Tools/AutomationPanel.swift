import SwiftUI

struct AutomationPanel: View {
    let model: Monitor
    private var desk: AutomationDesk { model.automation }
    private var engine: AutomationCenter { desk.engine }
    private var motion: Animation? { model.reduce ? nil : .smooth(duration: 0.23) }
    @State private var deleting: AutomationRule?
    @State private var clearing = false
    @State private var showTemplates = false

    var body: some View {
        Group {
            if let draft = desk.draft {
                RuleEditor(model: model, original: draft)
                    .id(draft.id).transition(.opacity)
            } else if desk.historyVisible {
                history.transition(.opacity)
            } else if engine.rules.isEmpty || showTemplates {
                templates.transition(.opacity)
            } else {
                library.transition(.opacity)
            }
        }
        .frame(width: 816, height: 335)
        .animation(motion, value: desk.draft?.id)
        .alert("删除规则？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { rule in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { withAnimation(motion) { engine.remove(rule.id) } }
        } message: { rule in
            Text(rule.condition + " 时" + rule.action.title)
        }
        .alert("清空运行记录？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { desk.clearHistory() }
        } message: { Text("保留所有规则和时间轴读数。") }
    }

    private func create(_ metric: RuleMetric) {
        showTemplates = false
        desk.begin(.example(metric))
    }

    private var templates: some View {
        HStack(spacing: 31) {
            VStack(alignment: .leading, spacing: 9) {
                RuleArtwork(reduce: model.reduce).frame(height: 125)
                Spacer(minLength: 6)
                Text("自动化").font(.system(size: 23, weight: .bold))
                Text("选一个条件，设定触发后的动作。")
                    .font(.system(size: 13, weight: .medium)).fixedSize()
                Spacer(minLength: 7)
                Button { create(.cpu) } label: {
                    Label("新建规则", systemImage: "plus").font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .foregroundStyle(.white).background(Color.onSurface, in: .rect(cornerRadius: 14))
                }
            }.padding(23).frame(width: 270).background(Color.sunny, in: .rect(cornerRadius: 21))
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("常用规则").font(.system(size: 18, weight: .bold))
                    Spacer()
                    if engine.rules.isEmpty {
                        Text("选择后可编辑").foregroundStyle(Color.subtle)
                    } else {
                        Button("返回我的规则") { withAnimation(motion) { showTemplates = false } }
                            .fontWeight(.semibold)
                    }
                }.frame(height: 40)
                Spacer()
                ForEach([RuleMetric.cpu, .memory, .battery, .write], id: \.self) { metric in
                    let rule = AutomationRule.example(metric)
                    Button { create(metric) } label: {
                        HStack(spacing: 14) {
                            icon(metric.symbol)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.condition).font(.system(size: 14.5, weight: .semibold)).fixedSize()
                                Text(rule.intervalText).foregroundStyle(Color.subtle).font(.system(size: 12))
                            }
                            Spacer()
                            Label(rule.action.title, systemImage: rule.action.symbol).fontWeight(.medium).fixedSize()
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.subtle)
                        }.padding(.trailing, 5).frame(height: 71).contentShape(Rectangle())
                    }
                    if metric != .write { Color.separatorLine.frame(height: 1).padding(.leading, 56) }
                }
            }
        }
    }

    private func icon(_ symbol: String, lit: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            .frame(width: 42, height: 42).background(lit ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 14))
    }

    private var library: some View {
        let count = engine.rules.filter(\.enabled).count
        let full = engine.rules.count >= AutomationCenter.limit
        return VStack(spacing: 13) {
            HStack(spacing: 10) {
                Text("我的规则").font(.system(size: 19, weight: .bold))
                Text(engine.paused ? "已暂停" : "\(count) 条启用").foregroundStyle(Color.subtle)
                Spacer()
                Button { engine.paused.toggle() } label: {
                    Label(engine.paused ? "恢复运行" : "全部暂停", systemImage: engine.paused ? "play.fill" : "pause.fill")
                        .frame(height: 33).padding(.horizontal, 12)
                        .background(engine.paused ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 11))
                }
                Button("常用规则") { withAnimation(motion) { showTemplates = true } }
                    .padding(.horizontal, 12).frame(height: 33).background(Color.canvasBase, in: .rect(cornerRadius: 11))
                    .disabled(full).opacity(full ? 0.5 : 1)
                Button { create(.cpu) } label: {
                    Label(full ? "已满 24 条" : "新建规则", systemImage: "plus")
                        .padding(.horizontal, 14).frame(height: 33).foregroundStyle(.white)
                        .background(Color.onSurface, in: .rect(cornerRadius: 11))
                }.disabled(full).opacity(full ? 0.5 : 1)
            }.fontWeight(.semibold)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(engine.rules) { rule in
                        savedRule(rule)
                        Color.separatorLine.frame(height: 1).padding(.leading, 55)
                    }
                }.padding(.trailing, 13)
            }
        }
    }

    private func savedRule(_ rule: AutomationRule) -> some View {
        let last = desk.receipts.first { $0.event.rule.id == rule.id }
        let progress = engine.progress(rule.id)
        return HStack(spacing: 15) {
            Button { desk.begin(rule) } label: {
                HStack(spacing: 13) {
                    icon(rule.metric.symbol, lit: rule.enabled && !engine.paused)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(rule.condition).font(.system(size: 14, weight: .semibold)).fixedSize()
                        Text(rule.intervalText + (rule.cooldown == 0 ? "" : "  ·  间隔 " + AutomationRule.duration(rule.cooldown)))
                            .font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
                    }.frame(width: 218, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(Color.subtle)
                    Label(rule.action.title, systemImage: rule.action.symbol)
                        .fontWeight(.medium).frame(width: 140, alignment: .leading)
                    Spacer(minLength: 0)
                    if let progress {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("已持续 \(Int(progress * Double(rule.hold))) 秒").monospacedDigit().fixedSize()
                            Capsule().fill(Color.separatorLine).frame(width: 119, height: 4)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.sunny).frame(width: 119 * progress)
                                }
                        }
                    } else {
                        Text(!rule.enabled ? "未启用" : engine.paused ? "已暂停" :
                                last.map { "上次 " + ChargeClock.time($0.event.date) } ?? "等待触发")
                            .foregroundStyle(Color.subtle).font(.system(size: 12.5)).monospacedDigit().fixedSize()
                    }
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Color.subtle).frame(width: 30, height: 32)
                }.contentShape(Rectangle())
            }.help("编辑规则")
            Toggle(rule.condition, isOn: Binding(get: { rule.enabled }, set: { value in
                var updated = rule
                updated.enabled = value
                engine.save(updated)
            })).toggleStyle(UndulaSwitch())
            Button { deleting = rule } label: {
                Image(systemName: "trash").foregroundStyle(Color.subtle).frame(width: 26, height: 32)
            }.accessibilityLabel("删除规则").help("删除规则")
        }.frame(height: 69)
    }

    private var history: some View {
        VStack(spacing: 10) {
            HStack {
                Text("运行记录").font(.system(size: 19, weight: .bold))
                Text("\(desk.receipts.count) 条").foregroundStyle(Color.subtle)
                Spacer()
                if !desk.receipts.isEmpty {
                    Button { clearing = true } label: {
                        Label("清空", systemImage: "trash").fontWeight(.semibold)
                            .padding(.horizontal, 12).frame(height: 33)
                            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                    }
                }
            }.frame(height: 35)
            if desk.receipts.isEmpty {
                EmptyInsight(title: "还没有运行记录", message: "规则触发后，这里会显示读数和执行结果。", icon: "bolt.horizontal.circle")
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(desk.receipts) { receipt in
                            let fire = receipt.event
                            HStack(spacing: 13) {
                                icon(fire.rule.metric.symbol, lit: true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(fire.rule.metric.title + "  " + fire.rule.metric.text(fire.value)).fontWeight(.semibold)
                                    Text(ChargeClock.stamp(fire.date, seconds: true)).foregroundStyle(Color.subtle)
                                }.monospacedDigit().fixedSize().frame(width: 203, alignment: .leading)
                                Text(fire.rule.action.title).fontWeight(.medium).frame(width: 117, alignment: .leading)
                                Text(receipt.outcome.rawValue).foregroundStyle(Color.subtle).fixedSize()
                                Spacer(minLength: 0)
                                if model.dayLog.enabled, let start = model.dayLog.points.first?.date, start <= fire.date {
                                    Button { model.focusRecording(fire.date) } label: {
                                        Label("回看", systemImage: "clock.arrow.circlepath")
                                            .padding(.horizontal, 13).frame(height: 31).fontWeight(.semibold)
                                            .background(.white, in: .rect(cornerRadius: 10))
                                    }
                                }
                            }.padding(.horizontal, 13).frame(height: 63)
                            .background(Color.canvasBase, in: .rect(cornerRadius: 15))
                            .help(fire.rule.condition + "  ·  " + fire.rule.intervalText)
                        }
                    }.padding(.trailing, 13)
                }
            }
        }
    }
}

private struct RuleArtwork: View {
    let reduce: Bool
    @State private var entered = false
    var body: some View {
        ZStack {
            Canvas { context, _ in
                var path = Path()
                path.move(to: CGPoint(x: 57, y: 64))
                path.addLine(to: CGPoint(x: 92, y: 64))
                path.addCurve(to: CGPoint(x: 146, y: 29), control1: CGPoint(x: 121, y: 64), control2: CGPoint(x: 107, y: 29))
                path.move(to: CGPoint(x: 92, y: 64))
                path.addCurve(to: CGPoint(x: 146, y: 99), control1: CGPoint(x: 121, y: 64), control2: CGPoint(x: 107, y: 99))
                context.stroke(path, with: .color(.onSurface), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            Circle().fill(Color.onSurface).frame(width: 13, height: 13).position(x: 94, y: 64)
            Circle().fill(Color.sunny).frame(width: 5, height: 5).position(x: 94, y: 64)
            glyph("waveform", side: 71, main: true).rotationEffect(.degrees(-8)).position(x: 42, y: 64)
            glyph("bell.fill", side: 52).rotationEffect(.degrees(9)).position(x: 166, y: 29)
            glyph("list.bullet.rectangle.fill", side: 52).rotationEffect(.degrees(-6)).position(x: 175, y: 99)
        }.accessibilityHidden(true)
        .onAppear { withAnimation(reduce ? nil : .spring(duration: 0.46, bounce: 0.23)) { entered = true } }
    }
    private func glyph(_ name: String, side: CGFloat, main: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: side * 0.42, weight: .bold))
            .foregroundStyle(main ? Color.sunny : Color.onSurface)
            .frame(width: side, height: side).background(main ? Color.onSurface : .white, in: .rect(cornerRadius: side * 0.32))
            .scaleEffect(entered || reduce ? 1 : 0.67)
    }
}
