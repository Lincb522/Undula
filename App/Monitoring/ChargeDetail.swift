import SwiftUI

struct ChargeDetail: View {
    let record: ChargeSession
    let remove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var state: String {
        switch record.finish {
        case .live: record.isCharging ? "正在充电" : "充电暂停"
        case .target: record.endPercent == record.target ? "已达充电上限" : "充电结束"
        case .full: "已充满"
        case .unplugged: "已拔电"
        case .stopped: "充电结束"
        case .interrupted: "记录中断"
        case .imported: "系统日志 · 估算"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(record.start, format: .dateTime.year().month().day())
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(state).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 25)
                    .background(record.isImported ? Color.canvasBase : Color.sunny, in: .capsule)
                if record.finish != .live {
                    Button(action: remove) {
                        Image(systemName: "trash").frame(width: 24, height: 29).foregroundStyle(Color.subtle)
                    }.accessibilityLabel("删除本次记录").help("删除本次记录")
                }
            }.frame(height: 32)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(record.startPercent)%").foregroundStyle(Color.subtle)
                Image(systemName: "arrow.right").font(.system(size: 27, weight: .medium)).foregroundStyle(Color.subtle)
                    .baselineOffset(5)
                Text("\(record.endPercent)%").contentTransition(reduce ? .identity : .numericText())
                Spacer()
                Text((record.gain > 0 ? "+" : "") + String(record.gain) + "%")
                    .font(.value(20)).padding(.horizontal, 12).frame(height: 34)
                    .background(Color.sunny, in: .rect(cornerRadius: 10))
                    .accessibilityLabel("电量变化 \(record.gain) 个百分点")
            }
            .font(.value(45)).monospacedDigit().frame(height: 68)
            .animation(reduce ? nil : .smooth(duration: 0.25), value: record.endPercent)
            if record.isImported {
                ChargeStrip(from: record.startPercent, to: record.endPercent, target: nil)
                    .frame(height: 66).padding(.vertical, 14)
            } else {
                ChargeCurve(record: record).frame(height: 94)
            }
            HStack {
                if record.isImported {
                    HStack(spacing: 6) {
                        Circle().fill(Color.onSurface).frame(width: 8, height: 8)
                        Text("原有电量")
                        Circle().fill(Color.sunny).frame(width: 8, height: 8).padding(.leading, 12)
                        Text("本次增加")
                    }
                    Spacer()
                } else {
                    Text(ChargeClock.time(record.start))
                    Spacer()
                    if record.hasGap { Text("缺少读数的时段已断开") }
                    Spacer()
                    if record.finish == .live && record.isCharging {
                        Text("现在")
                    } else if Calendar.current.isDate(record.start, inSameDayAs: record.end) {
                        Text(ChargeClock.time(record.end))
                    } else {
                        Text(ChargeClock.stamp(record.end, seconds: true))
                    }
                }
            }
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle).monospacedDigit().frame(height: 28)
            Color.separatorLine.frame(height: 1).padding(.top, 11).padding(.bottom, 14)
            ChargeFigures(record: record)
            SingleLineText(note)
                .font(.system(size: 11.5)).foregroundStyle(Color.subtle)
                .frame(maxWidth: .infinity, minHeight: 31, alignment: .bottomLeading)
        }.frame(height: 338)
    }

    private var note: String {
        if record.isImported { return "系统日志仅提供部分读数，无法确认实际充电时长和功率。" }
        if record.finish == .live && !record.isCharging { return "暂停期间不累计充电时长。若 5 分钟内恢复充电，会接着这次记录。" }
        if record.measuredSeconds == 0 { return "尚无连续的充电功率读数。时长只计算确认在充电的时段。" }
        let measured = ChargeFigures.duration(record.measuredSeconds)
        return "功率采样覆盖 \(measured)，估算充入 " + String(format: "%.2f Wh。", record.wattSeconds / 3600)
    }
}

private struct ChargeFigures: View {
    let record: ChargeSession
    var body: some View {
        HStack(spacing: 12) {
            if record.isImported {
                let sameDay = Calendar.current.isDate(record.start, inSameDayAs: record.end)
                ChargeValue(title: "起始读数", value: ChargeClock.time(record.start))
                ChargeValue(title: sameDay ? "末次读数" : "末次读数 · 次日",
                            value: ChargeClock.time(record.end))
                ChargeValue(title: "记录跨度", value: Self.duration(record.end.timeIntervalSince(record.start)))
            } else {
                ChargeValue(title: "充电时长", value: Self.duration(record.chargingSeconds))
                ChargeValue(title: "平均功率", value: watts(record.averageWatts))
                ChargeValue(title: "峰值功率", value: watts(record.peakWatts))
                ChargeValue(title: "适配器", value: record.adapterWatts.map { "\($0) W" } ?? "—")
            }
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let n = max(0, Int(seconds))
        if n >= 3600 { return "\(n / 3600) 小时 \(n / 60 % 60) 分" }
        if n >= 60 { return "\(n / 60) 分 \(n % 60) 秒" }
        return "\(n) 秒"
    }

    private func watts(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(1))) + " W" } ?? "—"
    }
}

private struct ChargeValue: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.subtle)
            Text(value).font(.value(19)).monospacedDigit().minimumScaleFactor(0.84)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A capacity scale, never an interpolated time series for sparse system logs.
struct ChargeStrip: View {
    let from: Int
    let to: Int
    let target: Int?
    var body: some View {
        Canvas { context, size in
            let step = size.width / 50
            for i in 0..<50 {
                let x = CGFloat(i) * step
                let cell = Path(roundedRect: CGRect(x: x, y: 4, width: step - 2.5, height: size.height - 8), cornerRadius: 3)
                context.fill(cell, with: .color(Color.onSurface.opacity(0.08)))
                for (level, color) in [(to, Color.sunny), (from, Color.onSurface)] {
                    let amount = min(1, max(0, CGFloat(level - 2 * i) / 2))
                    if amount > 0 {
                        var layer = context
                        if amount < 1 { layer.clip(to: Path(CGRect(x: x, y: 0, width: (step - 2.5) * amount, height: size.height))) }
                        layer.fill(cell, with: .color(color))
                    }
                }
            }
            if let target {
                let x = min(size.width - 2, size.width * CGFloat(target) / 100 - 1)
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5),
                             with: .color(Color.sunny))
            }
        }.accessibilityHidden(true)
    }
}

private struct ChargeCurve: View {
    let record: ChargeSession
    @State private var cursor: CGFloat?
    var body: some View {
        let readings = record.points
        let high = min(100, (readings.map(\.percent).max() ?? 100) + 3)
        let low = max(0, min(high - 10, (readings.map(\.percent).min() ?? 0) - 3))
        let duration = max(1, record.end.timeIntervalSince(record.start))
        Canvas { context, size in
            func x(_ point: ChargeSession.Point) -> CGFloat {
                5 + (size.width - 10) * point.date.timeIntervalSince(record.start) / duration
            }
            func y(_ percent: Int) -> CGFloat {
                6 + CGFloat(high - percent) / CGFloat(high - low) * (size.height - 12)
            }
            for fraction in [0.15, 0.5, 0.85] {
                let line = CGRect(x: 0, y: fraction * size.height, width: size.width, height: 1)
                context.fill(Path(line), with: .color(Color.separatorLine))
            }
            for (a,b) in zip(readings, readings.dropFirst()) where !b.gap {
                var path = Path()
                path.move(to: CGPoint(x: x(a), y: y(a.percent)))
                path.addLine(to: CGPoint(x: x(b), y: y(b.percent)))
                let active = a.charging && b.charging
                context.stroke(path, with: .color(active ? Color.onSurface : Color.subtle),
                               style: StrokeStyle(lineWidth: 2.25, lineCap: .round, dash: active ? [] : [3,4]))
                if active {
                    path.addLine(to: CGPoint(x: x(b), y: size.height))
                    path.addLine(to: CGPoint(x: x(a), y: size.height))
                    path.closeSubpath()
                    context.fill(path, with: .linearGradient(
                        Gradient(colors: [Color.sunny.opacity(0.7), Color.sunny.opacity(0.04)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                }
            }
            let selected = cursor.flatMap { target in
                readings.min { abs(x($0) - target) < abs(x($1) - target) }
            }
            guard let point = selected ?? readings.last else { return }
            let px = x(point), py = y(point.percent)
            if selected != nil {
                context.fill(Path(CGRect(x: px, y: 0, width: 1, height: size.height)), with: .color(Color.subtle))
                let watts = point.watts.map { String(format: " · %.1f W", $0) } ?? ""
                let label = ChargeClock.time(point.date) + " · \(point.percent)%" + watts
                let text = context.resolve(Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white))
                let width = ceil(text.measure(in: size).width) + 24
                let margin = width / 2 + 1
                let center = CGPoint(x: min(max(margin, px), size.width - margin), y: py < 46 ? size.height - 18 : 18)
                let rect = CGRect(x: center.x - width / 2, y: center.y - 13, width: width, height: 26)
                context.fill(Path(roundedRect: rect, cornerRadius: 9), with: .color(Color.onSurface))
                context.draw(text, at: center)
            }
            let circle = Path(ellipseIn: CGRect(x: px-4, y: py-4, width: 8, height: 8))
            context.fill(circle, with: .color(Color.sunny))
            context.stroke(circle, with: .color(Color.onSurface), lineWidth: 2)
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let position) = phase { cursor = position.x }
            else { cursor = nil }
        }
        .accessibilityLabel("实测电量曲线，最低 \(readings.map(\.percent).min() ?? 0)%，最高 \(readings.map(\.percent).max() ?? 0)%")
    }
}
