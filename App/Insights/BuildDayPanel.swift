import SwiftUI

/// Only full windows are comparable. Partial windows can still show observed peaks.
enum BuildDayMetric: String, Identifiable, CaseIterable {
    case elapsed = "构建耗时", cpu = "CPU 峰值", memory = "内存峰值", energy = "整机电耗估算"
    var id: Self { self }

    func value(_ window: BuildWindow) -> Double? {
        switch self {
        case .elapsed: window.record.duration
        case .cpu: window.peakCPU
        case .memory: window.peakMemory
        case .energy: window.wattHours
        }
    }

    func formatted(_ window: BuildWindow) -> String {
        switch self {
        case .elapsed: window.record.durationText
        case .cpu: Metric.cpu.value(window.peakCPU)
        case .memory: Metric.ram.value(window.peakMemory)
        case .energy: window.wattHours.map { String(format: "%.3f Wh", $0) } ?? "—"
        }
    }

    private func comparable(_ window: BuildWindow) -> Double? {
        self == .elapsed || window.coverage == 1 ? value(window) : nil
    }

    func ranked(_ windows: [BuildWindow]) -> [BuildWindow] {
        windows.filter { comparable($0) != nil }.sorted {
            let a = value($0) ?? 0, b = value($1) ?? 0
            return a == b ? $0.record.date > $1.record.date : a > b
        }
    }

    func change(_ current: BuildWindow, from previous: BuildWindow) -> String {
        guard let a = comparable(current), let b = comparable(previous) else { return "—" }
        let delta = a - b, amount = abs(delta)
        let sign = delta < 0 ? "−" : "+"
        switch self {
        case .elapsed:
            if amount < 0.0005 { return "持平" }
            if amount < 1 { return sign + String(format: "%.0f ms", amount * 1000) }
            if amount < 60 { return sign + String(format: "%.1f 秒", amount) }
            return sign + String(format: "%.1f 分", amount / 60)
        case .cpu:
            return amount < 0.05 ? "持平" : sign + String(format: "%.1f 个百分点", amount)
        case .memory:
            return amount < 0.005 ? "持平" : sign + String(format: "%.2f GB", amount)
        case .energy:
            return amount < 0.0005 ? "持平" : sign + String(format: "%.3f Wh", amount)
        }
    }
}

struct BuildDayPanel: View {
    let model: Monitor
    var preview: [BuildRecord]? = nil
    @State private var windows: [BuildWindow] = []
    @State private var choosing = false
    @State private var notice: String?
    @State private var pending = true
    @State private var request = 0

    private var choice: BuildWindow? { windows.first { $0.id == model.selectedBuildID } ?? windows.first }
    private var revision: Int {
        if model.dayLog.enabled { return model.dayLog.revision }
        return Int((model.latest?.date.timeIntervalSince1970 ?? 0) / 15)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                if let choice {
                    Button { choosing.toggle() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "hammer.fill")
                                .frame(width: 32, height: 32).background(Color.sunny, in: .rect(cornerRadius: 11))
                            SingleLineText(choice.record.title + "  ·  " + choice.record.variant)
                                .font(.system(size: 16, weight: .semibold)).allowsHitTesting(false)
                            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        }.contentShape(Rectangle())
                    }
                    .help("切换构建或按资源用量排序")
                    .popover(isPresented: $choosing, arrowEdge: .bottom) {
                        BuildDayPicker(windows: windows, selected: choice.id) {
                            model.selectedBuildID = $0
                            choosing = false
                        }
                    }
                } else { Text("Xcode 构建").font(.system(size: 18, weight: .bold)) }
                Spacer(minLength: 4)
                InsightLink(name: "构建目录") { model.settings(.permissions) }
                InsightLink(name: "刷新", icon: "arrow.clockwise") { request += 1 }.disabled(pending)
            }.frame(height: 34)
            if pending {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let choice {
                let priorID = BuildInsights(selected: choice.record, records: windows.map(\.record)).references.first?.id
                let prior = windows.first { $0.id == priorID }
                row(choice, title: "所选构建")
                if let prior {
                    row(prior, title: "上次同配置")
                    HStack(spacing: 12) {
                        Text("与上次相比").fontWeight(.medium).foregroundStyle(Color.subtle)
                            .frame(width: 119, alignment: .leading)
                        ForEach(BuildDayMetric.allCases) { metric in
                            SingleLineText(metric.change(choice, from: prior)).fontWeight(.semibold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(width: 92)
                    }.monospacedDigit().padding(.horizontal, 16).frame(height: 31)
                } else {
                    Text("还没有同工程、方案和配置的成功构建可供比较。")
                        .foregroundStyle(Color.subtle).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                    Text(model.dayLog.enabled ? "近 24 小时" : "近 15 分钟")
                    Text("·  峰值取自同期整机采样。采样不全时只对比耗时，功率缺失时不估算电耗。")
                }.font(.system(size: 12)).foregroundStyle(Color.subtle).frame(height: 18)
            } else {
                EmptyInsight(title: "暂时没有成功构建", message: notice ?? "在 Xcode 中完成一次构建后刷新。", icon: "hammer")
            }
        }
        .frame(width: 816, height: 335)
        .task(id: request) {
            pending = true
            if let preview {
                update(preview)
            } else {
                let result = await model.tasks.buildReport()
                guard !Task.isCancelled else { return }
                notice = result.notice
                update(result.records)
            }
            if let cursor = model.buildAtCursor {
                model.selectedBuildID = windows.first { $0.record.timeRange?.contains(cursor) == true }?.id
                model.buildAtCursor = nil
            }
            pending = false
        }
        .onChange(of: revision) {
            if !pending { update(windows.map(\.record)) }
        }
    }

    private func update(_ records: [BuildRecord]) {
        let points = model.dayLog.points, history = model.history
        windows = records.compactMap { record in
            guard record.status == "成功", record.timeRange != nil else { return nil }
            return BuildWindow(record, points: points, history: history)
        }
    }

    private func row(_ window: BuildWindow, title: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).fontWeight(.semibold)
                BuildTimestamp(record: window.record)
            }.frame(width: 119, alignment: .leading)
            ForEach(BuildDayMetric.allCases) { metric in
                VStack(alignment: .leading, spacing: 8) {
                    Text(metric.rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                    SingleLineText(metric.formatted(window)).font(.value(20)).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 7) {
                Text(window.coverage > 0 ? "覆盖 " + String(format: "%.0f%%", floor(100 * window.coverage)) : "无同期采样")
                    .foregroundStyle(Color.subtle)
                if let range = window.record.timeRange, window.coverage > 0, canOpen(window, range) {
                    Button {
                        model.selectedBuildID = window.id
                        if window.fromDay {
                            model.openDay(range: range)
                        } else {
                            model.review(from: range.lowerBound, to: range.upperBound, title: "Xcode · " + window.record.title)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("看曲线")
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                        }
                        .frame(width: 80, height: 27)
                        .background(Color.onSurface, in: .rect(cornerRadius: 9)).foregroundStyle(.white)
                    }
                }
            }.font(.system(size: 12, weight: .medium)).frame(width: 92)
        }.padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvasBase, in: .rect(cornerRadius: 15))
    }

    private func canOpen(_ window: BuildWindow, _ range: ClosedRange<Date>) -> Bool {
        if window.fromDay { return BuildWindow.canReview(window.record, points: model.dayLog.points) }
        return model.canReview(from: range.lowerBound, to: range.upperBound)
    }
}

private struct BuildTimestamp: View {
    let record: BuildRecord
    var body: some View {
        Text(record.date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute().second())
            .font(.system(size: 11.5, weight: .medium)).monospacedDigit().fixedSize().foregroundStyle(Color.subtle)
    }
}

private struct BuildDayPicker: View {
    let windows: [BuildWindow]
    let selected: URL
    let pick: (URL) -> Void
    @State private var metric: BuildDayMetric?
    @State private var search = ""
    var body: some View {
        let matching = windows.filter { $0.record.matches(search.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let rows = metric?.ranked(matching) ?? matching
        VStack(spacing: 11) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                TextField("搜索工程、方案或配置", text: $search).textFieldStyle(.plain)
                Text("\(rows.count) 次成功构建").foregroundStyle(Color.subtle).fixedSize()
            }.padding(.horizontal, 12).frame(height: 33)
                .background(Color.canvasBase, in: .rect(cornerRadius: 10))
            HStack(spacing: 6) {
                order(nil)
                ForEach(BuildDayMetric.allCases) { item in order(item) }
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { row in
                        Button { pick(row.id) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark").fontWeight(.semibold).opacity(row.id == selected ? 1 : 0)
                                BuildTimestamp(record: row.record).frame(width: 112, alignment: .leading)
                                SingleLineText(row.record.title + " · " + row.record.variant)
                                    .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false)
                                SingleLineText((metric ?? .elapsed).formatted(row), alignment: .trailing)
                                    .font(.value(14)).monospacedDigit().frame(width: 100)
                            }.padding(.horizontal, 10).frame(height: 35)
                                .background(row.id == selected ? Color.canvasBase : .clear, in: .rect(cornerRadius: 10))
                                .contentShape(Rectangle())
                        }.help(row.record.project + " · " + row.record.title + " · " + row.record.variant)
                    }
                }
            }.frame(height: 213).overlay {
                if rows.isEmpty {
                    Text(matching.isEmpty ? "没有匹配的构建" : "没有采样完整的记录").foregroundStyle(Color.subtle)
                }
            }
        }
        .padding(16).frame(width: 565).buttonStyle(SoftPress()).font(.system(size: 13))
        .background(Color.cardBase).foregroundStyle(Color.onSurface).environment(\.colorScheme, .light)
    }

    private func order(_ item: BuildDayMetric?) -> some View {
        Button { metric = item } label: {
            Text(item?.rawValue ?? "最近")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 29)
                .background(item == metric ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 9))
        }.accessibilityAddTraits(item == metric ? .isSelected : [])
            .help(item == nil ? "按构建时间从近到远" : "按数值从高到低，资源用量仅比较采样完整的构建")
    }
}
