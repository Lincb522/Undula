import SwiftUI

struct PowerPage: View {
    let sample: MachineSample?
    let history: [MachineSample]
    let target: Int
    let openCharges: () -> Void
    @State private var minutes = 5

    var body: some View {
        HStack(spacing: 16) {
            if let sample, let metric = PowerMetric(sample) {
                let trace = PowerTrace(history: history, metric: metric, end: sample.date, minutes: minutes)
                PowerTrend(
                    trace: trace, current: metric.value(sample), timestamp: sample.powerDetails.measuredAt,
                    minutes: $minutes
                )
                .powerSurface()
                BatteryDetails(
                    percent: sample.battery, state: ChargeStatus(sample.powerDetails).description(target: target) ?? sample.powerState,
                    charging: sample.isCharging, minutesLeft: sample.powerDetails.minutesRemaining,
                    cycles: sample.powerDetails.cycleCount, thermal: sample.thermal,
                    discharge: metric == .system ? sample.powerWatts : nil, openCharges: openCharges
                )
                .powerSurface()
                .frame(width: 266)
            } else {
                PowerUnavailable(sample: sample).powerSurface()
                    .overlay(alignment: .topTrailing) { ChargeLink(action: openCharges).padding(24) }
            }
        }
        .frame(width: 868, height: 468)
        .foregroundStyle(Color.onSurface)
        .lineLimit(1)
        .minimumScaleFactor(0.82)
    }
}

extension View {
    fileprivate func powerSurface() -> some View {
        padding(26)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.cardBase)
                    .shadow(color: Color.onSurface.opacity(0.045), radius: 7, y: 3)
            }
    }
}

private struct PowerUnavailable: View {
    let sample: MachineSample?

    var body: some View {
        VStack(spacing: 10) {
            if let sample {
                Text(sample.powerState).font(.system(size: 20, weight: .semibold))
                Text(sample.hasBattery ? "暂时无法读取电池和功率数据" : "未检测到内置电池或可用的功率传感器")
                    .font(.system(size: 14)).foregroundStyle(Color.subtle)
            } else {
                Text("正在读取电源信息").font(.system(size: 14)).foregroundStyle(Color.subtle)
            }
        }
    }
}

enum PowerMetric {
    case system, discharge, charge

    init?(_ sample: MachineSample) {
        if sample.systemWatts != nil {
            self = .system
        } else if sample.powerWatts != nil {
            self = .discharge
        } else if sample.battery != nil {
            self = .charge
        } else {
            return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "整机功率估算"
        case .discharge: "电池放电功率"
        case .charge: "电池电量"
        }
    }

    func value(_ sample: MachineSample) -> Double? {
        switch self {
        case .system: sample.systemWatts
        case .discharge: sample.powerWatts
        case .charge: sample.battery
        }
    }

    func formatted(_ number: Double) -> String {
        self == .charge
            ? "\(Int(number.rounded()))%" : "\(number.formatted(.number.precision(.fractionLength(1)))) W"
    }
}

struct PowerTrace {
    typealias Point = HistoryPoint

    let metric: PowerMetric
    let end: Date
    let span: TimeInterval
    let segments: [[Point]]
    let ceiling: Double
    let peak: Double?
    let average: Double?
    let energyWh: Double?
    let duration: TimeInterval

    init(history: [MachineSample], metric: PowerMetric, end: Date, minutes: Int) {
        self.metric = metric
        self.end = end
        let start = end.addingTimeInterval(-Double(minutes * 60))
        let upper = history.lastIndex { $0.date <= end }.map { $0 + 1 } ?? 0
        let lower = history[..<upper].lastIndex { $0.date < start }.map { $0 + 1 } ?? 0
        let recent = history[lower..<upper]
        var lines: [[Point]] = []
        var line: [Point] = []
        var integral = 0.0
        var seconds = 0.0
        var peak = 0.0
        // The left edge often falls between ticks. Retain only the in-window
        // part of the preceding reading, subject to the same gap rules.
        let maximumGap: TimeInterval = 12
        if let first = recent.first, lower > 0, first.date > start, !first.beginsSampling,
            first.date.timeIntervalSince(history[lower - 1].date) <= maximumGap,
            let current = metric.value(first), current.isFinite, current >= 0,
            let held = metric.value(history[lower - 1]), held.isFinite, held >= 0
        {
            line.append(Point(date: start, value: held))
            peak = held
        }
        let firstDate = line.first?.date ?? recent.first?.date ?? end
        span = max(10, end.timeIntervalSince(firstDate).rounded(.up))
        for sample in recent {
            guard let value = metric.value(sample), value.isFinite, value >= 0 else {
                if !line.isEmpty {
                    lines.append(line)
                    line = []
                }
                continue
            }
            if let last = line.last {
                let dt = sample.date.timeIntervalSince(last.date)
                if !sample.beginsSampling && dt > 0 && dt <= maximumGap {
                    // Hold the last reported load until the sensor changes. Don't integrate
                    // across sleep, missing sensors, or a different power measurement.
                    integral += last.value * dt
                    seconds += dt
                    if line.count >= 2 && value == last.value && line[line.count - 2].value == value {
                        line.removeLast()
                    }
                } else {
                    lines.append(line)
                    line = []
                }
            }
            line.append(Point(date: sample.date, value: value))
            peak = max(peak, value)
        }
        if !line.isEmpty { lines.append(line) }
        segments = lines
        self.peak = lines.isEmpty ? nil : peak
        ceiling = metric == .charge ? 100 : max(5, ceil(peak * 1.18 / 5) * 5)
        duration = seconds
        average = seconds > 0 ? integral / seconds : nil
        energyWh = seconds > 0 && metric != .charge ? integral / 3600 : nil
    }

    func x(_ date: Date) -> Double {
        1 - end.timeIntervalSince(date) / span
    }

    func point(at fraction: Double) -> Point? {
        let target = end.addingTimeInterval((fraction - 1) * span)
        for line in segments {
            if let last = line.last, last.date >= target,
                let value = line.last(where: { $0.date <= target })?.value
            {
                return Point(date: target, value: value)
            }
        }
        return nil
    }
}

private struct PowerTrend: View {
    let trace: PowerTrace
    let current: Double?
    let timestamp: Date?
    @Binding var minutes: Int
    @State private var cursor: Double?

    var body: some View {
        let point = cursor.flatMap(trace.point)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(trace.metric == .charge ? "电量变化" : trace.metric.title)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                HistoryRange(minutes: $minutes)
            }
            .frame(height: 32)
            if trace.metric == .charge {
                // With no wattage sensor the live percentage already appears in
                // the ring. Reserve this line for inspecting historical values.
                HStack(spacing: 10) {
                    if let point {
                        Text(trace.metric.formatted(point.value)).font(.value(18))
                        Text(point.date, format: .dateTime.hour().minute().second())
                            .foregroundStyle(Color.subtle)
                    } else {
                        Text("暂无功率读数").foregroundStyle(Color.subtle)
                    }
                }
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .frame(height: 34)
            } else {
                PowerReadout(value: current, timestamp: timestamp, point: point)
                    .frame(height: 94)
            }
            GeometryReader { geometry in
                InkPlot(
                    segments: trace.segments, end: trace.end, span: trace.span,
                    ceiling: trace.ceiling, cursor: point, stepped: true
                )
                .accessibilityLabel("电源历史趋势")
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        cursor = min(1, max(0, (location.x - 6) / max(geometry.size.width - 12, 1)))
                    case .ended: cursor = nil
                    }
                }
            }
            .padding(.top, 8)
            PowerTimes(start: trace.end.addingTimeInterval(-trace.span), end: trace.end)
                .padding(.top, 6)
            PowerSummary(trace: trace)
                .padding(.top, 24)
        }
        .onChange(of: minutes) { cursor = nil }
    }
}

private struct PowerReadout: View {
    let value: Double?
    let timestamp: Date?
    let point: PowerTrace.Point?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let number = point?.value ?? value {
                HStack(alignment: .lastTextBaseline, spacing: 7) {
                    Text(number, format: .number.precision(.fractionLength(1)))
                        .font(.value(56))
                        .foregroundStyle(Color.onSurface)
                    Text("W")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.subtle)
                }
                .accessibilityElement(children: .combine)
            }
            if let point {
                Text("\(point.date, format: .dateTime.hour().minute().second()) 的读数")
            } else if let timestamp {
                Text("更新于 \(timestamp, format: .dateTime.hour().minute().second())")
            }
        }
        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.subtle)
    }
}

private struct PowerTimes: View {
    let start: Date
    let end: Date

    var body: some View {
        ZStack {
            HStack {
                Text(start, format: .dateTime.hour().minute().second())
                Spacer()
                Text("现在")
            }
            Text(
                start.addingTimeInterval(end.timeIntervalSince(start) / 2),
                format: .dateTime.hour().minute().second())
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(Color.subtle)
    }
}

private struct PowerSummary: View {
    let trace: PowerTrace

    var body: some View {
        let percent = trace.metric == .charge
        let unit = percent ? "%" : "W"
        HStack(spacing: 12) {
            if !percent {
                PowerValue(label: "平均功率", digits: trace.average.map(formatted), unit: unit)
            }
            PowerValue(
                label: percent ? "最高电量" : "峰值功率",
                digits: trace.peak.map(formatted), unit: unit)
            if percent {
                PowerValue(
                    label: "有效时长",
                    digits: Duration.seconds(trace.duration)
                        .formatted(
                            .time(pattern: .minuteSecond)), unit: "")
            } else {
                PowerValue(label: "估算用电", digits: energyDigits, unit: (trace.energyWh ?? 0) < 1 ? "mWh" : "Wh")
                    .help("按图中有读数的时段估算，跳过睡眠和缺失数据。")
            }
        }
        .padding(.top, 19)
        .overlay(alignment: .top) { Rectangle().fill(Color.separatorLine).frame(height: 1) }
    }

    private func formatted(_ number: Double) -> String {
        number.formatted(.number.precision(.fractionLength(trace.metric == .charge ? 0 : 1)))
    }

    private var energyDigits: String? {
        guard let wh = trace.energyWh else { return nil }
        if wh < 1 { return (wh * 1000).formatted(.number.precision(.fractionLength(1))) }
        return wh.formatted(.number.precision(.fractionLength(2)))
    }
}

private struct PowerValue: View {
    let label: LocalizedStringKey
    let digits: String?
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(digits ?? "—").font(.value(24))
                if digits != nil && !unit.isEmpty {
                    Text(unit).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle).fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct BatteryDetails: View {
    let percent: Double?
    let state: String
    let charging: Bool
    let minutesLeft: Int?
    let cycles: Int?
    let thermal: String
    let discharge: Double?
    let openCharges: () -> Void

    var body: some View {
        let extras = (minutesLeft == nil ? 0 : 1) + (discharge == nil ? 0 : 1)
        let size = CGFloat(184 - extras * 17)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("电池状态").font(.system(size: 16, weight: .semibold)).fixedSize()
                Spacer()
                ChargeLink(action: openCharges)
            }.frame(height: 32)
            Spacer(minLength: 8)
            if let percent {
                ChargeLevel(percent: percent)
                    .frame(width: size, height: size)
                    .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 8)
            BatteryFact(label: "供电状态", value: state)
            if let minutesLeft {
                BatteryFact(
                    label: charging ? "预计充满" : "预计续航",
                    value: Duration.seconds(minutesLeft * 60).formatted(.time(pattern: .hourMinute)))
            }
            if let discharge {
                BatteryFact(label: "电池放电", value: PowerMetric.discharge.formatted(discharge))
            }
            BatteryFact(label: "系统热状态", value: thermal)
            if let cycles {
                BatteryFact(label: "循环次数", value: "\(cycles) 次")
            }
        }
    }
}

private struct ChargeLevel: View {
    let percent: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.canvasBase, lineWidth: 15)
            Circle().inset(by: 7.5)
                .trim(from: 0, to: max(0, min(1, percent / 100)))
                .stroke(Color.sunny, style: StrokeStyle(lineWidth: 15, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 3) {
                HStack(alignment: .lastTextBaseline, spacing: 2) {
                    Text("\(Int(percent.rounded()))").font(.value(percent.rounded() >= 100 ? 36 : 42))
                    Text("%").font(.system(size: 18, weight: .bold))
                }
                Text("剩余电量").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("剩余电量 \(Int(percent.rounded()))%")
    }
}

private struct BatteryFact: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(Color.subtle).fixedSize()
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 13.5))
        .frame(height: 43)
        .overlay(alignment: .top) { Rectangle().fill(Color.separatorLine).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}
