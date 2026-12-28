import SwiftUI

/// All arithmetic is anchored to the selected start time. Never use a newer
/// build, an overlapping run, or an incomplete result as a reference.
struct BuildInsights {
    let selected: BuildRecord
    let references: [BuildRecord]
    let timeline: [BuildRecord]
    let median: TimeInterval?

    init(selected: BuildRecord, records: [BuildRecord]) {
        self.selected = selected
        var seen: Set<URL> = [selected.id]
        let peers =
            records.filter { row in
                row.isComparable(to: selected) && row.hasOutcome && row.timeRange != nil
                    && seen.insert(row.id).inserted
            }
            .sorted { $0.date > $1.date }

        let prior = peers.filter {
            $0.status == "成功" && ($0.timeRange?.upperBound ?? .distantFuture) <= selected.date
        }
        references = Array(prior.prefix(10))
        let values = references.compactMap(\.duration).sorted()
        let middle = values.count / 2
        if values.isEmpty {
            median = nil
        } else if values.count.isMultiple(of: 2) {
            median = values[middle - 1] / 2 + values[middle] / 2
        } else {
            median = values[middle]
        }

        // Keep the visible window steady while the user moves along the chart.
        let ordered = (peers + [selected])
            .sorted {
                $0.date == $1.date ? $0.id.path < $1.id.path : $0.date < $1.date
            }
        let position = ordered.firstIndex { $0.id == selected.id } ?? 0
        let start = max(0, min(position - 5, ordered.count - 12))
        timeline = Array(ordered.dropFirst(start).prefix(12))
    }

    var change: Double? {
        guard selected.status == "成功", let median, median > 0, selected.timeRange != nil,
            let duration = selected.duration
        else { return nil }
        let delta = (duration - median) / median * 100
        return delta.isFinite ? delta : nil
    }

    func difference(_ field: KeyPath<BuildRecord, Int?>) -> Int? {
        guard selected.hasOutcome, let current = selected[keyPath: field],
            let last = references.first?[keyPath: field], current >= 0, last >= 0
        else { return nil }
        return current - last
    }
}

extension BuildRecord {
    fileprivate var hasOutcome: Bool { status == "成功" || status == "失败" }
    fileprivate func isComparable(to other: BuildRecord) -> Bool {
        // Separate same-named workspaces in different DerivedData directories.
        !project.isEmpty && project != "未标注工程" && !scheme.isEmpty && kind != "其他构建"
            && project == other.project && scheme == other.scheme
            && testing == other.testing && kind == other.kind && configuration == other.configuration
            && id.deletingLastPathComponent() == other.id.deletingLastPathComponent()
    }

    var variant: String {
        [kind, configuration].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var durationText: String {
        guard timeRange != nil, let duration else { return "—" }
        return Self.elapsed(duration)
    }

    fileprivate static func elapsed(_ duration: TimeInterval) -> String {
        if duration < 1 { return duration < 0.001 ? "<1 ms" : String(format: "%.0f ms", duration * 1000) }
        if duration >= 3600 { return String(format: "%.2f 小时", duration / 3600) }
        if duration >= 60 { return String(format: "%.1f 分", duration / 60) }
        return String(format: "%.1f 秒", duration)
    }
}

struct BuildReviewLink: View {
    let record: BuildRecord
    let review: ((BuildRecord) -> Void)?
    let canReview: ((BuildRecord) -> Bool)?
    var body: some View {
        if let review {
            if record.timeRange != nil && canReview?(record) == true {
                Button {
                    review(record)
                } label: {
                    Label("回看负载", systemImage: "waveform.path.ecg")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 13).frame(height: 31)
                        .background(Color.onSurface, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress()).fixedSize()
            } else {
                Text(record.timeRange == nil ? "缺少有效时间范围" : "该时段无采样")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                    .fixedSize().help("只可回看 \(AppBrand.name) 保留的同一时段整机采样")
            }
        }
    }
}

struct BuildComparison: View {
    let records: [BuildRecord]
    let matching: [BuildRecord]
    let selected: BuildRecord
    let pick: (BuildRecord) -> Void
    var review: ((BuildRecord) -> Void)?
    var canReview: ((BuildRecord) -> Bool)?
    @State private var hoverID: URL?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let data = BuildInsights(selected: selected, records: records)
        HStack(spacing: 20) {
            sidebar.frame(width: 245)
            Rectangle().fill(Color.separatorLine).frame(width: 1)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        SingleLineText(selected.title).font(.system(size: 17, weight: .bold))
                        HStack(spacing: 6) {
                            SingleLineText(selected.project + " · " + selected.variant)
                            Text("· " + stamp(selected)).monospacedDigit().fixedSize()
                        }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                    }
                    Spacer(minLength: 0)
                    BuildReviewLink(record: selected, review: review, canReview: canReview)
                }
                .frame(height: 49)
                Spacer(minLength: 7)
                numbers(data)
                Spacer(minLength: 10)
                chart(data)
                Spacer(minLength: 10)
                diagnostics(data)
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress())
    }

    private func stamp(_ row: BuildRecord) -> String {
        row.date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
    }

    private var sidebar: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(matching) { row in
                        let active = row.id == selected.id
                        Button {
                            pick(row)
                        } label: {
                            VStack(spacing: 7) {
                                HStack(spacing: 8) {
                                    SingleLineText(row.title).allowsHitTesting(false)
                                    Spacer(minLength: 0)
                                    Text(row.durationText).font(.value(13)).fixedSize()
                                }
                                .font(.system(size: 13, weight: .semibold))
                                HStack(spacing: 6) {
                                    Text(row.kind + " · " + row.status).fixedSize()
                                    Spacer(minLength: 0)
                                    Text(stamp(row)).monospacedDigit().minimumScaleFactor(0.85)
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(active ? Color.onSurface.opacity(0.80) : Color.subtle)
                            }
                            .lineLimit(1).padding(.horizontal, 12).frame(height: 55)
                            .background(
                                active ? Color.sunny : Color.canvasBase.opacity(0.56), in: .rect(cornerRadius: 12)
                            )
                            .contentShape(Rectangle())
                        }
                        .help([row.project, row.title, row.variant].joined(separator: " · "))
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(row.id)
                    }
                }
                .padding(.trailing, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selected.id, initial: true) { proxy.scrollTo(selected.id) }
        }
    }

    private func numbers(_ data: BuildInsights) -> some View {
        let change = data.change.map { abs($0) < 0.05 ? "持平" : String(format: "%+.1f%%", $0) }
        return HStack(spacing: 14) {
            number(selected.status + " · 用时", selected.durationText)
            number("成功中位数 · \(data.references.count) 次", data.median.map(BuildRecord.elapsed) ?? "—")
            number("相对中位数", change ?? "—")
        }
        .padding(.horizontal, 15).frame(height: 75)
        .background(Color.canvasBase.opacity(0.75), in: .rect(cornerRadius: 14))
        .help("限同目录、工程、方案、任务及配置，取开始前最近 10 次已完成且有耗时的成功记录。仅对成功记录计算耗时变化。")
    }

    private func number(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            ViewThatFits(in: .horizontal) {
                Text(value).font(.value(25)).fixedSize()
                Text(value).font(.value(20)).fixedSize()
                SingleLineText(value).font(.value(16))
            }
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func axisLabel(_ row: BuildRecord) -> String {
        guard row.status == "成功", row.timeRange != nil, let duration = row.duration else { return row.status }
        if duration < 0.1 { return "<0.1" }
        return String(format: duration < 100 ? "%.1f" : "%.0f", duration)
    }

    private func chart(_ data: BuildInsights) -> some View {
        let timeline = data.timeline
        let peak = timeline.compactMap { $0.timeRange == nil ? nil : $0.duration }.max() ?? 1
        let hovered = timeline.first { $0.id == hoverID }
        return VStack(spacing: 7) {
            HStack(spacing: 6) {
                Text("耗时趋势 · 秒").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                if let hovered {
                    Text("\(stamp(hovered)) · \(hovered.status) · \(hovered.durationText)").monospacedDigit()
                } else {
                    Text(timeline.count == 1 ? "暂无同条件记录" : "同条件记录 · 从早到晚")
                }
            }
            .lineLimit(1)
            if timeline.count == 1 {
                Text("相同工程、方案、任务和配置的记录会在这里对照")
                    .foregroundStyle(Color.subtle).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.canvasBase.opacity(0.45), in: .rect(cornerRadius: 12))
            } else {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(timeline) { row in
                        let active = row.id == selected.id
                        let height = row.timeRange == nil ? 0 : (row.duration ?? 0) / peak
                        Button {
                            pick(row)
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(
                                        active
                                            ? Color.sunny
                                            : row.status == "成功" ? Color.onSurface : Color.separatorLine
                                    )
                                    .frame(
                                        width: min(35, 314 / CGFloat(timeline.count)), height: max(3, 67 * height)
                                    )
                                    .opacity(hoverID != nil && hoverID != row.id ? 0.65 : 1)
                                    .animation(reduce ? nil : .smooth(duration: 0.18), value: height)
                                Text(axisLabel(row)).font(.value(11.5))
                                    .lineLimit(1).minimumScaleFactor(0.65)
                                    .foregroundStyle(active || row.status != "成功" ? Color.onSurface : Color.subtle)
                            }
                            .frame(maxWidth: .infinity, minHeight: 88, alignment: .bottom)
                            .contentShape(Rectangle())
                        }
                        .onHover { isOver in
                            if isOver { hoverID = row.id } else if hoverID == row.id { hoverID = nil }
                        }
                        .accessibilityLabel("\(stamp(row))，\(row.status)，\(row.durationText)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .frame(height: 112)
        .onChange(of: selected.id) { hoverID = nil }
    }

    private func diagnostics(_ data: BuildInsights) -> some View {
        HStack(spacing: 10) {
            Text(data.references.isEmpty || !selected.hasOutcome ? "本次诊断" : "较上次成功")
                .foregroundStyle(Color.subtle).fixedSize()
            Spacer(minLength: 0)
            diagnostic("错误", data, \.errors)
            diagnostic("警告", data, \.warnings)
            if selected.testing { diagnostic("测试失败", data, \.failures) }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(height: 39)
        .overlay(alignment: .top) { Rectangle().fill(Color.separatorLine).frame(height: 1) }
        .help("括号内为本次与上一次同条件成功记录的差值。没有读数时显示横线。")
    }

    private func diagnostic(_ label: String, _ data: BuildInsights, _ field: KeyPath<BuildRecord, Int?>)
        -> some View
    {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Color.subtle)
            Text(selected[keyPath: field].map(String.init) ?? "—").font(.value(14))
            if let difference = data.difference(field) {
                Text(difference == 0 ? "(持平)" : difference > 0 ? "(+\(difference))" : "(\(difference))")
                    .foregroundStyle(Color.subtle)
            }
        }
        .monospacedDigit()
    }
}
