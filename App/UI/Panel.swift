import AppKit
import SwiftUI

extension Metric {
    // The notch, floating panel and menu share the same compact units.
    func panelReading(_ value: Double?) -> (number: String, unit: String, divisor: Double) {
        guard let value, value.isFinite else { return ("—", "", 1) }
        if rate, value < 0.9995 {
            return (String(format: "%.0f", value * 1000), "KB/s", 0.001)
        }
        var divisor = 1.0
        var suffix = unit
        if rate || self == .disk {
            // Switch before rounding would introduce another digit.
            if value >= 999_500 {
                divisor = 1_000_000
                suffix = rate ? "TB/s" : "PB"
            } else if value >= 999.5 {
                divisor = 1000
                suffix = rate ? "GB/s" : "TB"
            }
        }
        let amount = value / divisor
        let decimal = (rate || self == .disk || self == .ram || self == .watts) && amount < 99.95
        return (String(format: decimal ? "%.1f" : "%.0f", amount), suffix, divisor)
    }

    func panelValue(_ value: Double?) -> String {
        let parts = panelReading(value)
        let space = parts.unit.isEmpty || parts.unit == "%" ? "" : " "
        return parts.number + space + parts.unit
    }
}

let bigSize = CGSize(width: 338, height: 165)
let stripHeight: CGFloat = 26
struct Strip: View {
    let model: Monitor
    var body: some View {
        let m = model.panelMetric
        HStack(spacing: 9) {
            if model.start != nil {
                Image(systemName: "timer").foregroundStyle(Color.sunny)
                Text(model.remaining).monospacedDigit()
            } else {
                Image(systemName: m.symbol)
                Text(m.short).opacity(0.88)
            }
            Spark(series: model.series(21))
                .frame(minWidth: 16, maxWidth: 60).frame(height: 17)
            Text(m.panelValue(model.current(m))).font(.value(12)).monospacedDigit().layoutPriority(1)
        }
        .foregroundStyle(.white).font(.system(size: 11.5, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.9).padding(.horizontal, 12)
        .frame(width: model.topWidth, height: stripHeight)
    }
}
@MainActor final class HandleView: NSView {
    var handle: ((NSPoint, NSPoint, Bool) -> Void)?
    private var initial: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { initial = NSEvent.mouseLocation }
    override func mouseDragged(with event: NSEvent) {
        guard let start = initial else { return }
        handle?(start, NSEvent.mouseLocation, false)
    }
    override func mouseUp(with event: NSEvent) {
        if let start = initial { handle?(start, NSEvent.mouseLocation, true) }
        initial = nil
    }
}
struct Handle: NSViewRepresentable {
    let model: Monitor
    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.handle = model.drag
        return view
    }
    func updateNSView(_ nsView: HandleView, context: Context) { nsView.handle = model.drag }
}

private struct PanelGrip: View {
    let model: Monitor
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Handle(model: model)
            .frame(width: 116, height: 21)
            .overlay {
                Capsule().fill(hovering ? Color.sunny : .white.opacity(0.50))
                    .frame(width: hovering ? 54 : 40, height: 4)
                    .offset(y: -2)
                    .animation(reduce ? nil : .snappy(duration: 0.18), value: hovering)
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
            .help("拖出悬浮窗，拖回顶部中央吸附")
    }
}

struct RoundAction: View {
    let symbol: String
    let tip: String
    var doIt: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: doIt) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered ? Color.black : Color.white.opacity(0.90))
                .frame(width: 26, height: 26)
                .background(hovered ? Color.sunny : .clear, in: Circle())
        }
        .buttonStyle(SoftPress()).help(tip).accessibilityLabel(tip)
        .onHover { hovered = $0 }
    }
}

// Only the plot reads the short history. No polling, transition per sample or glass in this drawing.
private struct PanelPlot: View {
    let series: Series
    let totalGB: Double?
    let powerState: String?
    private var caption: String {
        switch series.metric {
        case .ram:
            if let totalGB, totalGB.isFinite, totalGB > 0 { return String(format: "共 %.0f GB", totalGB) }
        case .power:
            if let powerState, !powerState.isEmpty { return powerState }
        default: break
        }
        return "峰值 " + series.metric.panelValue(series.maximum)
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text("近 \(Int(series.span)) 秒")
                Spacer(minLength: 2)
                if series.maximum != nil { Text(caption) }
            }
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.76))
            .lineLimit(1)
            .minimumScaleFactor(0.95)
            if series.maximum == nil {
                Text(series.entries.count < 2 ? "正在采样" : "暂无读数")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(maxHeight: .infinity)
            } else {
                Canvas { context, size in
                    let bottom = size.height - 5
                    let width = max(0, size.width - 8)
                    let height = max(0, bottom - 5)
                    let bars = series.metric.rate
                    let step = max(1, width / max(series.span, 1))
                    let ceiling =
                        (series.metric == .cpu || series.metric == .gpu)
                        ? min(100, max(20, (series.maximum ?? 0) * 1.15)) : max(0.001, series.ceiling)
                    var path = Path()
                    var area = Path()
                    var columns = Path()
                    var previous: CGPoint?
                    var lastDate: Date?
                    func finish() {
                        guard let previous else { return }
                        area.addLine(to: CGPoint(x: previous.x, y: bottom))
                        area.closeSubpath()
                    }
                    for entry in series.entries {
                        if entry.beginsSampling
                            || (lastDate.map { entry.date.timeIntervalSince($0) > 7.5 } ?? false)
                        {
                            finish()
                            previous = nil
                        }
                        lastDate = entry.date
                        guard let reading = series.metric.reading(entry), reading.isFinite else {
                            finish()
                            previous = nil
                            continue
                        }
                        let fraction = min(1, max(0, reading / ceiling))
                        let point = CGPoint(x: 4 + series.fraction(entry) * width, y: bottom - fraction * height)
                        if bars {
                            columns.move(to: CGPoint(x: point.x, y: bottom))
                            columns.addLine(to: CGPoint(x: point.x, y: min(point.y, bottom - 0.01)))
                            continue
                        }
                        if let previous {
                            let dx = (point.x - previous.x) * 0.4
                            let c1 = CGPoint(x: previous.x + dx, y: previous.y)
                            let c2 = CGPoint(x: point.x - dx, y: point.y)
                            path.addCurve(to: point, control1: c1, control2: c2)
                            area.addCurve(to: point, control1: c1, control2: c2)
                        } else {
                            path.move(to: point)
                            path.addLine(to: point)
                            area.move(to: CGPoint(x: point.x, y: bottom))
                            area.addLine(to: point)
                        }
                        previous = point
                    }
                    if bars {
                        context.stroke(
                            columns, with: .color(.sunny),
                            style: .init(lineWidth: min(4, step * 0.62), lineCap: .round))
                    } else {
                        finish()
                        context.fill(
                            area,
                            with: .linearGradient(
                                Gradient(colors: [.sunny.opacity(0.42), .sunny.opacity(0.015)]),
                                startPoint: .zero, endPoint: .init(x: 0, y: bottom)))
                        context.stroke(
                            path, with: .color(.sunny),
                            style: .init(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                        if let previous {
                            let dot = Path(
                                ellipseIn: CGRect(
                                    x: previous.x - 3.25, y: previous.y - 3.25, width: 6.5, height: 6.5))
                            context.fill(dot, with: .color(.sunny))
                            context.stroke(dot, with: .color(.black.opacity(0.85)), lineWidth: 1.5)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.metric.title + "历史曲线")
        .accessibilityValue(series.maximum == nil ? "暂无读数" : caption)
    }
}

private struct PanelTile: View {
    let metric: Metric
    let reading: Double?
    let totalGB: Double?
    let select: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let presentation = metric.panelReading(reading)
        Button(action: select) {
            HStack(spacing: 5) {
                gauge.frame(width: 19, height: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text(metric.short).font(.system(size: 10.5, weight: .medium)).opacity(0.76)
                    HStack(alignment: .lastTextBaseline, spacing: 2) {
                        Text(presentation.number).font(.value(15))
                        Text(presentation.unit).font(.value(10.5)).opacity(0.86).fixedSize()
                    }
                    .minimumScaleFactor(0.88)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(hovered ? Color.black : .white)
            .padding(.leading, 8).padding(.trailing, 4)
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(hovered ? Color.sunny : .white.opacity(0.087), in: .rect(cornerRadius: 13))
        }
        .buttonStyle(SoftPress())
        .help("显示" + metric.title)
        .accessibilityLabel(metric.title)
        .accessibilityValue(metric.value(reading))
        .onHover { hovered = $0 }
        .animation(reduce ? nil : .easeOut(duration: 0.13), value: hovered)
    }

    @ViewBuilder private var gauge: some View {
        if metric == .ram || metric == .cpu, let reading, reading.isFinite {
            let cap = metric == .ram ? max(1, totalGB ?? 1) : 100
            ZStack {
                Circle().stroke(lineWidth: 3).opacity(0.2)
                Circle().trim(from: 0, to: min(1, max(0, reading / cap)))
                    .stroke(style: .init(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1.5)
        } else if metric == .power, let reading, reading.isFinite {
            Canvas { ctx, size in
                let rect = CGRect(x: 0.8, y: 3.4, width: 15.5, height: 12.2)
                ctx.stroke(Path(roundedRect: rect, cornerRadius: 3.1), with: .foreground, lineWidth: 1.5)
                ctx.fill(
                    Path(roundedRect: .init(x: 18, y: 7.4, width: 1, height: 4.2), cornerRadius: 0.5),
                    with: .foreground)
                let inner = CGRect(x: 2.8, y: 5.4, width: 11.5 * min(1, max(0, reading / 100)), height: 8.2)
                ctx.fill(Path(roundedRect: inner, cornerRadius: 1.5), with: .foreground)
            }
        } else {
            Image(systemName: metric == .net ? "arrow.down.circle" : metric.symbol)
                .font(.system(size: 17, weight: .medium))
        }
    }
}

private struct PanelTitle: View {
    let model: Monitor
    let floating: Bool

    var body: some View {
        let metric = model.panelMetric
        HStack(spacing: 7) {
            Image(systemName: metric.symbol).font(.system(size: 14, weight: .semibold))
            Text(metric.title).font(.system(size: 13, weight: .semibold))
            if model.start != nil {
                Label(model.remaining, systemImage: "timer").font(.value(11.5))
                    .foregroundStyle(Color.sunny)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                RoundAction(symbol: "arrow.up.left.and.arrow.down.right", tip: "打开主窗口") {
                    model.action(.open)
                }
                RoundAction(symbol: floating ? "arrow.up.to.line" : "pip", tip: floating ? "贴回屏幕顶部" : "移到桌面") {
                    model.action(floating ? .attach : .detach)
                }
                RoundAction(symbol: floating ? "xmark" : "chevron.up", tip: floating ? "隐藏" : "收起") {
                    model.action(floating ? .hide : .collapse)
                }
            }
            .padding(.horizontal, 2)
            .background(.black.opacity(0.18), in: Capsule())
        }
        .lineLimit(1).minimumScaleFactor(0.84)
        .padding(.leading, 6).padding(.trailing, 1).frame(height: 28)
    }
}

private struct PanelMain: View {
    let model: Monitor
    var body: some View {
        let m = model.panelMetric
        let value = model.current(m)
        let text = m.panelReading(value)
        let replay = model.adaptiveEnabled && model.signal != nil
        Button {
            model.action(replay ? .replay : .open)
        } label: {
            HStack(spacing: 12) {
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text(text.number).font(.value(44)).tracking(-1.4).monospacedDigit()
                    Text(text.unit).font(.value(18)).foregroundStyle(.white.opacity(0.76)).fixedSize()
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: m.rate || m == .ram || m == .disk ? 139 : 111, alignment: .leading)
                PanelPlot(
                    series: model.series(48), totalGB: model.latest?.totalGB, powerState: model.latest?.powerState
                )
                .frame(height: 50)
            }
            .padding(.horizontal, 6).frame(height: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .help(replay ? "回看最近 15 分钟" : "打开主窗口")
        .accessibilityLabel(m.title)
        .accessibilityValue(m.value(value))
        .accessibilityHint(replay ? "回看最近 15 分钟" : "打开主窗口")
        .contextMenu {
            Button("回看最近 15 分钟") { model.action(.replay) }
            Toggle("跟随负载变化", isOn: Binding(get: { model.adaptiveEnabled }, set: { model.adaptiveEnabled = $0 }))
            if model.usage.enabled {
                Button("键鼠节奏 · 已活跃 " + String(model.usage.rhythm.activeMinutes) + " 分钟") {
                    model.action(.rhythm)
                }
            }
        }
    }
}

private struct PanelFoot: View {
    let model: Monitor
    var body: some View {
        Color.clear
            .overlay(alignment: .leading) {
                if model.adaptiveEnabled, let signal = model.signal {
                    Text(signal.rawValue).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.sunny)
                        .lineLimit(1).minimumScaleFactor(0.95).frame(maxWidth: 90, alignment: .leading)
                } else if model.usage.enabled {
                    Button {
                        model.action(.rhythm)
                    } label: {
                        Label("活跃 " + String(model.usage.rhythm.activeMinutes) + " 分", systemImage: "keyboard")
                            .lineLimit(1).minimumScaleFactor(0.93).frame(maxWidth: 90, alignment: .leading)
                    }
                    .buttonStyle(SoftPress()).font(.system(size: 10.5, weight: .medium)).opacity(0.85)
                }
            }
            .overlay(alignment: .trailing) {
                Button {
                    model.action(.replay)
                } label: {
                    Label("回看", systemImage: "gobackward").fixedSize().frame(height: 21)
                }
                .buttonStyle(SoftPress()).font(.system(size: 11, weight: .semibold)).opacity(0.87)
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
    }
}

struct OpenPanel: View {
    let model: Monitor
    let floating: Bool
    var underCamera = false
    var body: some View {
        VStack(spacing: 0) {
            if !underCamera { PanelTitle(model: model, floating: floating) }
            PanelMain(model: model)
            HStack(spacing: 5) {
                ForEach(model.panelMetrics) { m in
                    PanelTile(metric: m, reading: model.current(m), totalGB: model.latest?.totalGB) {
                        model.choose(m)
                    }
                }
            }
            PanelFoot(model: model)
        }
        .padding(.top, 4)
        .padding(.horizontal, 14)
        .frame(
            width: underCamera ? model.openedWidth - 2 * ear : bigSize.width,
            height: underCamera ? 137 : bigSize.height)
    }
}
struct Surface: View {
    var model: Monitor
    var body: some View {
        if model.mode != .hidden {
            visible
        }
    }
    private var visible: some View {
        let floating = model.mode == .floating
        let open = model.expanded || floating
        return Group {
            if model.wrapped && !floating {
                WrappedPanel(model: model, open: open)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                let r: CGFloat = floating ? 29 : 0
                let lower: CGFloat = open ? 29 : 13
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: r, bottomLeadingRadius: lower, bottomTrailingRadius: lower,
                    topTrailingRadius: r)
                ZStack(alignment: .top) {
                    if open {
                        OpenPanel(model: model, floating: floating)
                            .transition(
                                .opacity.combined(with: .scale(scale: model.reduce ? 1 : 0.97, anchor: .top)))
                    } else {
                        Button {
                            model.action(.expand)
                        } label: {
                            Strip(model: model)
                        }
                        .buttonStyle(SoftPress()).transition(.opacity)
                    }
                }
                .frame(
                    width: open ? bigSize.width : model.topWidth, height: open ? bigSize.height : stripHeight,
                    alignment: .top
                )
                .background {
                    if floating {
                        shape.fill(.black.opacity(0.18))
                    } else {
                        shape.fill(
                            LinearGradient(
                                colors: [.black.opacity(0.72), .black.opacity(open ? 0.04 : 0.35)],
                                startPoint: .top, endPoint: .bottom))
                    }
                }
                .clipShape(shape)
                .shell(in: shape, anchored: !floating)
                .contentShape(shape)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .overlay(alignment: .bottom) {
            if open {
                PanelGrip(model: model)
            }
        }
    }
}
