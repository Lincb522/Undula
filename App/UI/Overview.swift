import SwiftUI

extension Metric {
    func display(_ value: Double?) -> (number: String, unit: String) {
        let parts = panelReading(value)
        return (parts.number, parts.unit)
    }
}

extension Series {
    fileprivate func historyPoint(_ sample: MachineSample) -> HistoryPoint? {
        guard let reading = metric.reading(sample), reading.isFinite else { return nil }
        return HistoryPoint(date: sample.date, value: reading)
    }
    var segments: [[HistoryPoint]] {
        var segments = [[HistoryPoint]]()
        var line = [HistoryPoint]()
        for sample in entries {
            let point = historyPoint(sample)
            let gap = line.last.map { sample.date.timeIntervalSince($0.date) > 7.5 } ?? false
            if (point == nil || gap || sample.beginsSampling) && !line.isEmpty {
                segments.append(line)
                line = []
            }
            if let point { line.append(point) }
        }
        if !line.isEmpty { segments.append(line) }
        return segments
    }
}

extension Metric {
    fileprivate var label: String {
        ["CPU", "内存", "网络", "电池", "磁盘", "GPU", "磁盘读取", "磁盘写入", "上传", "温度", "功率"][id]
    }
}

struct ValueText: View {
    let metric: Metric
    let number: Double?
    var size: CGFloat = 48
    var body: some View {
        let parts = metric.display(number)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            // Live samples update directly. Per-digit rolling effects redraw blurred glyphs on every frame.
            Text(parts.number).font(.value(size)).monospacedDigit().tracking(-size * 0.036)
            if !parts.unit.isEmpty {
                Text(parts.unit)
                    .font(
                        .system(size: size * (parts.unit == "%" ? 0.53 : 0.42), weight: .semibold, design: .rounded)
                    )
                    .foregroundStyle(Color.subtle).fixedSize()
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
    }
}

private struct MetricGlyph: View {
    let metric: Metric
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 24, y: size.height / 24)
            var p = Path()
            func line(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat) {
                p.move(to: .init(x: x, y: y))
                p.addLine(to: .init(x: a, y: b))
            }
            switch metric {
            case .cpu:
                p.addRoundedRect(
                    in: .init(x: 4.2, y: 4.2, width: 15.6, height: 15.6), cornerSize: .init(width: 4, height: 4))
                for z: CGFloat in [8.4, 12, 15.6] {
                    line(z, 2, z, 4)
                    line(z, 20, z, 22)
                    line(2, z, 4, z)
                    line(20, z, 22, z)
                }
                ctx.fill(
                    Path(roundedRect: .init(x: 8, y: 8, width: 8, height: 8), cornerRadius: 2), with: .foreground)
            case .ram:
                for y: CGFloat in [6.5, 12, 17.5] {
                    if y > 7 {
                        line(2.5, y - 0.3, 11, y + 4)
                        p.addQuadCurve(to: .init(x: 13, y: y + 4), control: .init(x: 12, y: y + 4.5))
                        p.addLine(to: .init(x: 21.5, y: y - 0.3))
                    } else {
                        p.move(to: .init(x: 2.5, y: y))
                        p.addLine(to: .init(x: 12, y: 2))
                        p.addLine(to: .init(x: 21.5, y: y))
                        p.addLine(to: .init(x: 12, y: 11))
                        p.closeSubpath()
                    }
                }
            case .net:
                line(7, 4.5, 7, 20.5)
                line(2.4, 16, 7, 20.6)
                p.addLine(to: .init(x: 11.6, y: 16))
                line(17, 19.5, 17, 3.5)
                line(12.4, 8, 17, 3.4)
                p.addLine(to: .init(x: 21.6, y: 8))
            case .power:
                p.addRoundedRect(
                    in: .init(x: 1.8, y: 6, width: 18, height: 12), cornerSize: .init(width: 3, height: 3))
                line(22.5, 10.5, 22.5, 13.5)
                ctx.fill(
                    Path(roundedRect: .init(x: 4.5, y: 8.7, width: 10.8, height: 6.6), cornerRadius: 1.3),
                    with: .foreground)
            case .gpu, .temperature, .watts, .upload, .read, .write:
                return
            case .disk:
                p.addRoundedRect(
                    in: .init(x: 2, y: 4, width: 20, height: 16), cornerSize: .init(width: 3, height: 3))
                line(2, 13, 22, 13)
                line(16, 16.5, 18, 16.5)
            }
            ctx.stroke(p, with: .foreground, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

private struct CardTitle: View {
    let metric: Metric
    var hint: String = ""
    var body: some View {
        HStack(spacing: 9) {
            MetricGlyph(metric: metric).frame(width: 20, height: 20)
            Text(metric.label).font(.system(size: 16, weight: .semibold)).fixedSize()
            Spacer()
            if !hint.isEmpty {
                SingleLineText(hint, alignment: .trailing).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.subtle).allowsHitTesting(false).help(hint)
            }
            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.subtle).frame(width: 24, height: 24)
                .background(Color.canvasBase.opacity(0.8), in: Circle())
        }
        .frame(height: 25)
    }
}

private struct CPUCard: View {
    let series: Series
    let moment: MachineSample?
    var body: some View {
        let latest = moment ?? series.entries.last
        VStack(alignment: .leading, spacing: 0) {
            CardTitle(metric: .cpu, hint: series.maximum.map { "峰值  " + Metric.cpu.value($0) } ?? "")
            Spacer().frame(height: 8)
            HStack(alignment: .bottom) {
                ValueText(metric: .cpu, number: latest?.cpu)
                Spacer()
                if let cpu = latest?.cpu, let system = latest?.systemCPU {
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(
                            "用户  "
                                + Metric.cpu.value(
                                    max(0, cpu.rounded(.toNearestOrEven) - system.rounded(.toNearestOrEven))))
                        Text("系统  " + Metric.cpu.value(system))
                    }
                    .foregroundStyle(Color.subtle).font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit().padding(.bottom, 6)
                }
            }
            Spacer()
            InkPlot(
                segments: series.segments, end: series.end, span: series.span,
                ceiling: max(10, (series.maximum ?? 1) * 1.10),
                cursor: moment.flatMap(series.historyPoint), stepped: false, compact: true, accent: true
            )
            .frame(height: 89).padding(.horizontal, -4)
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 13)
    }
}

private struct MemoryGauge: View {
    let ratio: Double?
    var body: some View {
        let value = min(1, max(0, ratio ?? 0))
        ZStack {
            Circle().stroke(Color.separatorLine, lineWidth: 15)
            Circle().trim(from: 0, to: value)
                .stroke(Color.onSurface, style: StrokeStyle(lineWidth: 15, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if ratio != nil {
                Circle().fill(Color.sunny).frame(width: 8, height: 8)
                    .offset(y: -55).rotationEffect(.degrees(value * 360))
            }
            Text(ratio == nil ? "—" : String(format: "%.0f%%", value * 100))
                .font(.value(25)).tracking(-0.6)
        }
        .frame(width: 110, height: 110)
    }
}

private struct MemoryCard: View {
    let sample: MachineSample?
    var body: some View {
        let total = sample?.totalGB ?? 0
        let used = sample?.memoryGB
        let ratio = total > 0 ? used.map { $0 / total } : nil
        VStack(alignment: .leading, spacing: 0) {
            CardTitle(metric: .ram)
            Spacer().frame(height: 8)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    ValueText(metric: .ram, number: used)
                    Text("共 \(Int(total.rounded())) GB").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.subtle)
                    Spacer()
                    HStack(spacing: 5) {
                        Circle().fill(Color.onSurface).frame(width: 5, height: 5)
                        Text("内存压力" + (sample?.pressure ?? "—")).font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Color.subtle)
                }
                Spacer()
                MemoryGauge(ratio: ratio).padding(.trailing, 11)
            }
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 24)
    }
}

private struct Throughput: View {
    let series: Series
    let uploading: Bool
    let moment: MachineSample?
    private func value(_ sample: MachineSample?) -> Double? {
        uploading ? sample?.upMB : sample?.downMB
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: uploading ? "arrow.up" : "arrow.down")
                        .font(.system(size: 11.5, weight: .bold))
                    Text(uploading ? "上传" : "下载")
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                ValueText(metric: .net, number: value(moment ?? series.entries.last), size: 29)
            }
            .frame(width: 151, alignment: .leading)
            Canvas { ctx, size in
                let count = 38
                let width = size.width / CGFloat(count)
                var readings = Array(repeating: 0.0, count: count)
                for item in series.entries {
                    let idx = min(count - 1, Int(series.fraction(item) * CGFloat(count)))
                    if let v = value(item) { readings[idx] = max(readings[idx], v) }
                }
                let maxRate = max(0.001, readings.max() ?? 0)
                let focus = moment.map { min(count - 1, Int(series.fraction($0) * CGFloat(count))) }
                for (i, v) in readings.enumerated() {
                    let h = max(3.5, (size.height - 2) * v / maxRate)
                    let rect = CGRect(x: width * CGFloat(i), y: size.height - h, width: width * 0.62, height: h)
                    let style: Color =
                        v == 0 ? .separatorLine : (uploading ? Color.subtle.opacity(0.55) : .onSurface)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: width * 0.31), with: .color(focus == i ? .goldLine : style))
                    if focus == i {
                        let band = CGRect(x: rect.minX - 1, y: 0, width: rect.width + 2, height: size.height)
                        ctx.fill(Path(roundedRect: band, cornerRadius: 3), with: .color(.sunny.opacity(0.4)))
                    }
                }
            }
            .frame(height: 42)
        }
    }
}

private struct NetworkCard: View {
    let series: Series
    let moment: MachineSample?
    var body: some View {
        VStack(spacing: 0) {
            CardTitle(metric: .net, hint: (moment ?? series.entries.last)?.networkName ?? "")
            Spacer()
            Throughput(series: series, uploading: false, moment: moment)
            Spacer()
            Throughput(series: series, uploading: true, moment: moment)
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 22)
    }
}

private struct BatteryMeter: View {
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        GeometryReader { g in
            let count = 26
            let space: CGFloat = 3
            let width = (g.size.width - CGFloat(count - 1) * space) / CGFloat(count)
            HStack(spacing: space) {
                ForEach(0..<count, id: \.self) { i in
                    let ratio = min(1, max(0, level * Double(count) / 100 - Double(i)))
                    RoundedRectangle(cornerRadius: 3.5).fill(Color.separatorLine)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color.sunny).frame(width: width * ratio)
                        }
                        .clipShape(.rect(cornerRadius: 3.5))
                        .frame(width: width)
                }
            }
            .animation(reduce ? nil : .smooth(duration: 0.32), value: level)
        }
    }
}

private struct BatteryCard: View {
    let sample: MachineSample?
    var body: some View {
        let metric: Metric = sample?.hasBattery == false ? .disk : .power
        let reading = metric.reading(sample)
        VStack(alignment: .leading, spacing: 0) {
            CardTitle(metric: metric, hint: sample?.powerState ?? "")
            Spacer().frame(height: 8)
            ValueText(metric: metric, number: reading)
            Spacer()
            if metric == .power, let reading {
                BatteryMeter(level: reading).frame(height: 35)
            }
            Spacer()
            HStack(spacing: 5) {
                if metric == .disk {
                    Text("启动磁盘可用空间")
                } else if let w = sample?.systemWatts {
                    Text(String(format: "整机功率  %.1f W", w))
                } else if let w = sample?.powerWatts {
                    Text(String(format: "放电功率  %.1f W", w))
                } else {
                    Text("电池电量")
                }
                Spacer()
                if let n = sample?.powerDetails.cycleCount { Text("循环  \(n) 次") }
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 24)
    }
}

struct MetricDetail: View {
    let model: Monitor
    let metric: Metric
    var change: ((Metric) -> Void)? = nil
    var dismiss: () -> Void
    @State private var cursor: CGFloat?
    var body: some View {
        let series = Series(metric, history: model.history, limit: model.span)
        let point = cursor.flatMap(series.nearest)
        let displayed = point ?? model.latest
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button(action: dismiss) {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left")
                        Text("全部指标")
                    }
                    .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 11).frame(height: 32)
                    .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }
                .buttonStyle(SoftPress()).keyboardShortcut(.cancelAction)
                Text(metric.title).font(.system(size: 18, weight: .semibold))
                if let change, metric.rate {
                    let alternate: Metric =
                        metric == .upload ? .net : metric == .net ? .upload : metric == .read ? .write : .read
                    Button("切换" + alternate.short) {
                        cursor = nil
                        change(alternate)
                    }
                    .font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 11).frame(height: 32)
                    .background(Color.canvasBase, in: .rect(cornerRadius: 11)).buttonStyle(SoftPress())
                }
                Spacer()
                if metric == .power {
                    ChargeLink(action: model.openCharges)
                }
                if metric == .ram {
                    Button("内存清理") { model.openMemoryCleanup() }
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 33)
                        .background(Color.sunny, in: .rect(cornerRadius: 11))
                        .buttonStyle(SoftPress())
                }
                Button {
                    model.choose(metric)
                } label: {
                    Label(
                        model.choice == metric ? "已用于刘海和悬浮窗" : "在刘海和悬浮窗显示",
                        systemImage: model.choice == metric ? "checkmark" : "pin"
                    )
                    .font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 14).frame(height: 33)
                    .foregroundStyle(model.choice == metric ? Color.subtle : .white)
                    .background(model.choice == metric ? Color.canvasBase : .onSurface, in: .rect(cornerRadius: 11))
                }
                .disabled(model.choice == metric).buttonStyle(SoftPress())
            }
            HStack(alignment: .center, spacing: 23) {
                ValueText(metric: metric, number: metric.reading(displayed), size: 56)
                VStack(alignment: .leading, spacing: 7) {
                    if let displayed {
                        Text(displayed.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                    }
                    Text(metric.detail(displayed))
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
                Spacer()
                VStack(alignment: .trailing, spacing: 7) {
                    Text("平均   " + metric.value(series.mean))
                    Text("峰值   " + metric.value(series.maximum))
                }
                .font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .frame(height: 85)
            GeometryReader { g in
                InkPlot(
                    segments: series.segments, end: series.end, span: series.span, ceiling: series.ceiling,
                    cursor: point.flatMap(series.historyPoint), stepped: false
                )
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): cursor = min(1, max(0, (p.x - 6) / max(1, g.size.width - 12)))
                    case .ended: cursor = nil
                    }
                }
            }
            HStack {
                Text(series.end.addingTimeInterval(-series.span), format: .dateTime.hour().minute().second())
                Spacer()
                Text(series.end.addingTimeInterval(-series.span / 2), format: .dateTime.hour().minute().second())
                Spacer()
                Text("现在")
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle).monospacedDigit()
        }
        .padding(28).modifier(SurfaceStyle())
    }
}

/// Open the plot from the tile the user picked. Both edges travel independently
/// so the first corner stays pinned instead of zooming text or rescaling chart data.
private struct TileOpening: ViewModifier, Animatable {
    let right: Bool
    let bottom: Bool
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let w = 426 + 442 * progress
        let h = 226 + 242 * progress
        content
            .mask(alignment: Alignment(horizontal: right ? .trailing : .leading,
                                       vertical: bottom ? .bottom : .top)) {
                RoundedRectangle(cornerRadius: 24, style: .continuous).frame(width: w, height: h)
            }
            .opacity(min(1, progress * 4))
    }
}

struct Overview: View {
    let model: Monitor
    private var selected: Metric? { model.overviewDetail }
    @State private var hover: Metric?
    @Environment(\.accessibilityReduceMotion) private var reduce
    private func opening(_ metric: Metric) -> AnyTransition {
        guard !reduce else { return .opacity }
        let right = metric == .ram || metric == .power || metric == .disk
        let bottom = ![.ram, .cpu].contains(metric)
        return .modifier(active: TileOpening(right: right, bottom: bottom, progress: 0),
                         identity: TileOpening(right: right, bottom: bottom, progress: 1))
    }
    private func tile<Body: View>(_ metric: Metric, @ViewBuilder content: () -> Body) -> some View {
        Button {
            withAnimation(reduce ? nil : .snappy(duration: 0.34, extraBounce: 0.01)) {
                model.overviewDetail = metric
                hover = nil
            }
        } label: {
            content().frame(width: 426, height: 226).modifier(SurfaceStyle(raised: hover == metric))
                .offset(y: hover == metric && !reduce ? -1.5 : 0)
        }
        .buttonStyle(SoftPress()).help("查看" + metric.title + "趋势")
        .onHover { over in if over { hover = metric } else if hover == metric { hover = nil } }
        .animation(reduce ? nil : .easeOut(duration: 0.16), value: hover == metric)
        .contextMenu {
            if metric == .ram { Button("内存清理") { model.openMemoryCleanup() } }
            if metric == .power { Button("充电记录") { model.openCharges() } }
            Button("在刘海和悬浮窗显示") { model.choose(metric) }
        }
    }
    var body: some View {
        ZStack {
            if let selected, model.metrics.contains(selected) || selected == .upload {
                MetricDetail(model: model, metric: selected, change: { model.overviewDetail = $0 }) {
                    withAnimation(reduce ? nil : .smooth(duration: 0.2)) { model.overviewDetail = nil }
                }
                .transition(opening(selected)).zIndex(2)
            } else {
                let moment = model.overviewCursor.sample
                let history = model.overviewCursor.clip?.samples ?? model.history
                let sample = moment ?? model.latest
                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        tile(.cpu) { CPUCard(series: Series(.cpu, history: history, limit: model.span), moment: moment) }
                        tile(.ram) { MemoryCard(sample: sample) }
                    }
                    HStack(spacing: 16) {
                        tile(.net) { NetworkCard(series: Series(.net, history: history, limit: model.span), moment: moment) }
                        tile(model.latest?.hasBattery == false ? .disk : .power) {
                            BatteryCard(sample: sample)
                        }
                    }
                }
                .transaction { if moment != nil { $0.disablesAnimations = true; $0.animation = nil } }
                .transition(.opacity).zIndex(1)
            }
        }
    }
}
