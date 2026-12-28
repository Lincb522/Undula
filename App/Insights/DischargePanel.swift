import SwiftUI

/// One continuous run of measured battery use, clipped to the available history.
struct DischargeSpan: Identifiable {
    struct Window {
        let range: ClosedRange<Date>
        let from: Double
        let to: Double
        var seconds: Double { range.upperBound.timeIntervalSince(range.lowerBound) }
        var drop: Double { from - to }
    }

    struct Step {
        let date: Date
        let level: Double
    }

    let whole: Window
    let fastest: Window?
    let watts: Double?
    let steps: [Step]
    var id: Date { whole.range.lowerBound }

    static func collect(_ points: [DayPoint]) -> [Self] {
        var result: [Self] = []
        var start: Int?
        for (i, point) in points.enumerated() {
            let valid = point.onBattery && point.battery.map { (0...100).contains($0) } == true
            if let first = start, !valid || !point.follows(points[i-1]) {
                if let span = Self(points[first..<i]) { result.append(span) }
                start = nil
            }
            if valid && start == nil { start = i }
        }
        if let start, let span = Self(points[start...]) { result.append(span) }
        return result.reversed()
    }

    private init?(_ run: ArraySlice<DayPoint>) {
        guard run.count >= 2, let first = run.first, let last = run.last,
              let from = first.battery, let to = last.battery else { return nil }
        let full = Window(range: first.date...last.date, from: from, to: to)
        var changes = [Step(date: first.date, level: from)]
        var left = run.startIndex
        var peak: Window?
        var wattSeconds: Double? = 0
        for i in run.indices.dropFirst() {
            let point = run[i], previous = run[i-1]
            guard let level = point.battery else { return nil }
            if level != previous.battery { changes.append(Step(date: point.date, level: level)) }
            if let sum = wattSeconds, let a = previous.powerWatts, let b = point.powerWatts,
               a.isFinite, b.isFinite, a > 0, b > 0 {
                wattSeconds = sum + (a + b) / 2 * point.date.timeIntervalSince(previous.date)
            } else {
                wattSeconds = nil
            }
            // Use the nearest real reading at least 15 minutes back. Never interpolate
            // a battery percentage or extrapolate a rate from a short downward step.
            while left + 1 < i && point.date.timeIntervalSince(run[left + 1].date) >= 900 {
                left += 1
            }
            guard point.date.timeIntervalSince(run[left].date) >= 900,
                  let earlier = run[left].battery, earlier - level >= 2 else { continue }
            let window = Window(range: run[left].date...point.date, from: earlier, to: level)
            if let peak, peak.drop / peak.seconds >= window.drop / window.seconds { continue }
            peak = window
        }
        whole = full
        fastest = peak
        watts = wattSeconds.map { $0 / full.seconds }
        steps = changes
    }
}

private func levelText(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...1))) + "%"
}

struct DischargePanel: View {
    let model: Monitor
    @State private var spans: [DischargeSpan] = []

    var body: some View {
        Group {
            if !model.dayLog.enabled {
                placeholder("24 小时时间轴已关闭", subtitle: "开启后可查看电池供电的时段。", disabled: true)
            } else if let selected = spans.first(where: { $0.whole.range.contains(model.selectedDischarge ?? .distantFuture) }) ?? spans.first {
                HStack(spacing: 23) {
                    sessions(selected)
                    detail(selected).id(selected.id).transition(.opacity)
                }
            } else if model.dayLog.loading {
                ProgressView().controlSize(.small)
            } else {
                placeholder("暂无电池供电记录", subtitle: "使用电池时开始记录，接入电源、睡眠或采样中断后分段。")
            }
        }
        .frame(width: 816, height: 290)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress()).lineLimit(1)
        .onChange(of: model.dayLog.revision, initial: true) {
            spans = DischargeSpan.collect(model.dayLog.points)
        }
    }

    private func placeholder(_ title: String, subtitle: String, disabled: Bool = false) -> some View {
        VStack(spacing: 12) {
            Image(systemName: disabled ? "pause.fill" : "battery.75percent")
                .font(.system(size: 24, weight: .semibold))
                .frame(width: 66, height: 62).background(Color.sunny, in: .rect(cornerRadius: 20))
                .rotationEffect(.degrees(-7)).padding(.bottom, 5)
            Text(title).font(.system(size: 18, weight: .semibold))
            Text(subtitle).foregroundStyle(Color.subtle)
            if disabled {
                Button { model.settings(.privacy) } label: {
                    Label("数据与隐私", systemImage: "arrow.up.right")
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }
            }
        }
    }

    private func sessions(_ selected: DischargeSpan) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("开始时间").fontWeight(.semibold)
                Spacer()
                Text("\(spans.count) 段").foregroundStyle(Color.subtle)
            }.padding(.horizontal, 9)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(spans) { span in
                        let current = selected.id == span.id
                        Button {
                            withAnimation(model.reduce ? nil : .smooth(duration: 0.18)) {
                                model.selectedDischarge = span.whole.range.upperBound
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(ChargeClock.stamp(span.id, seconds: true)).fontWeight(.semibold)
                                    Text(levelText(span.whole.from) + "  →  " + levelText(span.whole.to))
                                        .font(.value(13)).foregroundStyle(current ? .white : Color.subtle)
                                }.monospacedDigit().fixedSize()
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(current ? Color.sunny : .subtle)
                            }
                            .padding(.horizontal, 14).frame(height: 60)
                            .foregroundStyle(current ? .white : Color.onSurface)
                            .background(current ? Color.onSurface : .canvasBase, in: .rect(cornerRadius: 14))
                        }.accessibilityAddTraits(current ? .isSelected : [])
                    }
                }.padding(.trailing, 12)
            }
        }.frame(width: 222)
    }

    private func detail(_ span: DischargeSpan) -> some View {
        let full = span.whole
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                value("电池用时", String(format: "%02d:%02d:%02d", Int(full.seconds) / 3600, Int(full.seconds) / 60 % 60, Int(full.seconds) % 60))
                value("电量变化", levelText(full.from) + " → " + levelText(full.to))
                value("平均放电功率", span.watts.map { String(format: "%.1f W", $0) } ?? "—")
                    .help("全段都有放电功率读数时，按采样间隔加权平均。")
                link("回看整段", range: full.range)
            }
            Spacer()
            DischargeChart(span: span).frame(height: 101)
            HStack {
                Text(ChargeClock.stamp(full.range.lowerBound, seconds: true))
                Spacer()
                Text(ChargeClock.stamp(full.range.upperBound, seconds: true))
            }.font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.subtle).padding(.top, 6)
            Spacer()
            HStack(spacing: 10) {
                if let peak = span.fastest {
                    Image(systemName: "arrow.down.right").font(.system(size: 15, weight: .bold))
                        .frame(width: 32, height: 32).background(Color.sunny, in: .circle)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("掉电最快的 15 分钟").fontWeight(.semibold)
                        Text(ChargeClock.time(peak.range.lowerBound) + " – " + ChargeClock.time(peak.range.upperBound))
                            .font(.system(size: 12)).foregroundStyle(Color.subtle).monospacedDigit()
                    }
                    Spacer()
                    Text(levelText(peak.from) + " → " + levelText(peak.to)).font(.value(16))
                    link("回看这段", range: peak.range)
                } else {
                    Image(systemName: "clock").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.subtle)
                    Text(full.seconds < 900 ? "这段还没满 15 分钟" : "这段没有明显掉电").fontWeight(.semibold)
                    Spacer()
                    Text("连续 15 分钟下降至少 2 个百分点时标记").font(.system(size: 12)).foregroundStyle(Color.subtle)
                }
            }.padding(.horizontal, 15).frame(height: 67)
                .background(Color.canvasBase, in: .rect(cornerRadius: 15))
                .help("每次向前取满 15 分钟的最近一条实测读数，按单位时间降幅比较。")
        }
    }

    private func link(_ title: String, range: ClosedRange<Date>) -> some View {
        Button { model.openDay(range: range) } label: {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 13).frame(height: 33)
            .background(Color.onSurface, in: .rect(cornerRadius: 11))
        }.fixedSize()
    }

    private func value(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            Text(detail).font(.value(19)).monospacedDigit().minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DischargeChart: View {
    let span: DischargeSpan

    var body: some View {
        Canvas { ctx, size in
            let levels = span.steps.map(\.level)
            let low = levels.min() ?? 0, high = levels.max() ?? 0
            let width = size.width - 10
            func x(_ date: Date) -> CGFloat {
                5 + width * date.timeIntervalSince(span.id) / span.whole.seconds
            }
            func y(_ level: Double) -> CGFloat {
                size.height / 2 + ((low + high) / 2 - level) / max(2, high - low) * (size.height - 26)
            }
            if let peak = span.fastest {
                let left = x(peak.range.lowerBound), right = x(peak.range.upperBound)
                ctx.fill(Path(roundedRect: CGRect(x: left, y: 0, width: right-left, height: size.height),
                              cornerRadius: 8), with: .color(.sunny))
            }
            var line = Path()
            var height = y(span.whole.from)
            line.move(to: CGPoint(x: 5, y: height))
            for point in span.steps.dropFirst() {
                let position = x(point.date)
                line.addLine(to: CGPoint(x: position, y: height))
                height = y(point.level)
                line.addLine(to: CGPoint(x: position, y: height))
            }
            line.addLine(to: CGPoint(x: width + 5, y: height))
            var fill = line
            fill.addLine(to: CGPoint(x: width + 5, y: size.height))
            fill.addLine(to: CGPoint(x: 5, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .color(.onSurface.opacity(0.055)))
            ctx.stroke(line, with: .color(.onSurface), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            for (a, b) in [(5.0, y(span.whole.from)), (width + 5, height)] {
                ctx.fill(Path(ellipseIn: CGRect(x: a-4.5, y: b-4.5, width: 9, height: 9)), with: .color(.onSurface))
            }
        }.accessibilityHidden(true)
    }
}
