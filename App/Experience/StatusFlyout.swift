import SwiftUI

enum StatusAction {
    case open
    case metric(Metric)
    case toggleNotch, toggleFloating, settings, record
}

/// The menu window reads the same snapshots as the main dashboard. It has no clock or sampler of its own.
struct StatusFlyout: View {
    static let size = CGSize(width: 352, height: 380)
    let model: Monitor
    let perform: (StatusAction) -> Void

    var body: some View {
        let latest = model.latest
        let minute = Series(.cpu, history: model.history, limit: 60)
        let secondary: Metric = latest?.hasBattery == false ? .disk : .power
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 0) {
            FlyoutHeader(recording: model.start != nil, remaining: model.remaining, perform: perform)
                .frame(height: 31)
                .padding(.bottom, 11)
            Button {
                perform(.metric(.cpu))
            } label: {
                FlyoutCPU(series: minute)
            }
            .buttonStyle(FlyoutPress()).help("查看 CPU 占用详情")
            .padding(.bottom, 8)
            HStack(spacing: 8) {
                Button {
                    perform(.metric(.ram))
                } label: {
                    FlyoutCapacity(metric: .ram, sample: latest)
                }
                .help("查看内存占用和压力")
                Button {
                    perform(.metric(secondary))
                } label: {
                    FlyoutCapacity(metric: secondary, sample: latest)
                }
                .help(secondary == .power ? "查看电池电量" : "查看可用磁盘空间")
            }
            .buttonStyle(FlyoutPress()).padding(.bottom, 8)
            FlyoutNetwork(series: minute, perform: perform)
                .padding(.bottom, 11)
            FlyoutControls(mode: model.mode, perform: perform)
                .frame(height: 35)
        }
        .padding(13)
        .frame(width: Self.size.width, height: Self.size.height)
        .lineLimit(1).minimumScaleFactor(0.92)
        .foregroundStyle(Color.onSurface)
        .background(Color.canvasBase, in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.82), lineWidth: 1).allowsHitTesting(false) }
        .clipShape(shape)
        .environment(\.colorScheme, .light)
    }
}

private struct FlyoutPress: ButtonStyle {
    var background: Color = .cardBase
    var radius: CGFloat = 16
    var bordered = true

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, background: background, radius: radius, bordered: bordered)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let background: Color
        let radius: CGFloat
        let bordered: Bool
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .background(background, in: shape)
                .overlay {
                    if hovered {
                        if bordered {
                            shape.strokeBorder(Color.onSurface.opacity(0.16), lineWidth: 1)
                        } else {
                            shape.fill(Color.onSurface.opacity(0.065))
                        }
                    }
                }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduce ? 0.976 : 1)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovered = $0 }
                .animation(reduce ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduce ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
        }
    }
}

private struct FlyoutHeader: View {
    let recording: Bool
    let remaining: String
    let perform: (StatusAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            PulseMark().frame(width: 23, height: 23)
                .frame(width: 30, height: 30)
                .background(Color.sunny, in: .rect(cornerRadius: 10))
            Text(AppBrand.name).font(.system(size: 17, weight: .heavy)).tracking(-0.45)
            Spacer(minLength: 0)
            Button {
                perform(.record)
            } label: {
                HStack(spacing: 6) {
                    Circle().strokeBorder(lineWidth: 1.5)
                        .overlay { Circle().padding(3.5) }.frame(width: 14, height: 14)
                    Text(recording ? "剩余  " + remaining : "性能记录")
                        .font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                }
                .padding(.horizontal, 10).frame(height: 30)
            }
            .buttonStyle(FlyoutPress(background: recording ? .sunny : .cardBase, radius: 11))
            .help(recording ? "打开当前性能记录" : "打开性能记录")
            Button {
                perform(.settings)
            } label: {
                Image(systemName: "gearshape").font(.system(size: 15, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(FlyoutPress(background: .clear, radius: 10, bordered: false))
            .accessibilityLabel("设置").help("打开设置")
        }
        .padding(.leading, 2)
    }
}

private struct FlyoutNumber: View {
    let metric: Metric
    let value: Double?
    let size: CGFloat
    var totalGB: Double? = nil

    var body: some View {
        let parts = metric.panelReading(value)
        HStack(alignment: .firstTextBaseline, spacing: metric.unit == "%" ? 2 : 4) {
            Text(parts.number).font(.value(size)).tracking(-0.035 * size).monospacedDigit()
            if let totalGB, totalGB.isFinite, totalGB > 0 {
                // The denominator follows the displayed value, even across the GB/TB boundary.
                let unit = parts.unit.isEmpty ? "GB" : parts.unit
                let total = String(format: parts.divisor == 1 ? "%.0f" : "%.1f", totalGB / parts.divisor)
                Text("/ " + total + " " + unit)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.subtle).monospacedDigit().fixedSize()
            } else if !parts.unit.isEmpty {
                Text(parts.unit)
                    .font(
                        .system(
                            size: max(11, size * (metric.unit == "%" ? 0.53 : 0.46)),
                            weight: .semibold, design: .rounded)
                    )
                    .foregroundStyle(Color.subtle).fixedSize()
            }
        }
        .minimumScaleFactor(0.8)
    }
}

private struct FlyoutCPU: View {
    let series: Series
    @State private var cursor: CGFloat?

    var body: some View {
        let hovered = cursor.flatMap(series.nearest)
        let value = hovered?.cpu ?? series.entries.last?.cpu
        let point = hovered.flatMap { sample in
            sample.cpu.map { HistoryPoint(date: sample.date, value: $0) }
        }
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("CPU 占用").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Group {
                    if let hovered {
                        Text(hovered.date, format: .dateTime.hour().minute().second())
                    } else if let peak = series.maximum {
                        Text("近 \(Int(series.span)) 秒  ·  峰值 " + Metric.cpu.value(peak))
                    } else {
                        Text("等待采样")
                    }
                }
                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(Color.subtle)
            }
            .frame(height: 17)
            HStack(spacing: 7) {
                FlyoutNumber(metric: .cpu, value: value, size: 39)
                    .frame(width: 94, alignment: .leading)
                GeometryReader { area in
                    InkPlot(
                        segments: series.segments, end: series.end, span: series.span,
                        ceiling: max(10, (series.maximum ?? 1) * 1.08), cursor: point,
                        stepped: false, compact: true, accent: true
                    )
                    .accessibilityHidden(true)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p):
                            cursor = min(1, max(0, (p.x - 6) / max(1, area.size.width - 12)))
                        case .ended: cursor = nil
                        }
                    }
                }
            }
            .frame(height: 53)
        }
        .padding(.horizontal, 14).frame(height: 92)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU 占用率")
        .accessibilityValue(Metric.cpu.value(value))
    }
}

private struct FlyoutCapacity: View {
    let metric: Metric
    let sample: MachineSample?

    private var total: Double? {
        switch metric {
        case .ram: sample?.totalGB
        case .power: 100
        default: sample?.hardware.diskTotalGB
        }
    }

    private var status: String {
        guard let sample else { return "" }
        switch metric {
        case .ram: return "压力" + sample.pressure
        case .power: return sample.powerState
        default: return total == nil ? "" : "可用空间"
        }
    }

    var body: some View {
        let value = metric.reading(sample)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(metric == .ram ? "内存" : metric == .power ? "电池" : "启动磁盘")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Text(status).foregroundStyle(Color.subtle)
                    .font(.system(size: 11, weight: .medium))
            }
            .frame(height: 17)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                FlyoutNumber(
                    metric: metric, value: value, size: 27,
                    totalGB: metric == .power ? nil : total)
                if metric == .power && sample?.isCharging == true {
                    Image(systemName: "bolt.fill").font(.system(size: 11)).accessibilityHidden(true)
                }
            }
            .frame(height: 41)
            if metric == .disk && total == nil {
                Label("可用空间", systemImage: "internaldrive")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.subtle)
                    .frame(height: 10)
            } else {
                CapacityTrack(value: value, total: total, battery: metric == .power)
                    .frame(height: 10)
            }
        }
        .padding(.horizontal, 14).frame(maxWidth: .infinity).frame(height: 90)
    }
}

private struct CapacityTrack: View {
    let value: Double?
    let total: Double?
    let battery: Bool

    var body: some View {
        Canvas { context, size in
            let known = value?.isFinite == true && total?.isFinite == true && (total ?? 0) > 0
            let fraction = known ? min(1, max(0, (value ?? 0) / (total ?? 1))) : 0
            if battery {
                let count = 20
                let stride = (size.width + 2) / CGFloat(count)
                var segments = Path()
                for index in 0..<count {
                    segments.addRoundedRect(
                        in: .init(
                            x: CGFloat(index) * stride, y: 0,
                            width: stride - 2, height: size.height),
                        cornerSize: .init(width: 2, height: 2))
                }
                context.fill(segments, with: .color(.separatorLine))
                context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * fraction, height: size.height)))
                context.fill(segments, with: .color(.sunny))
            } else {
                let track = Path(roundedRect: .init(x: 0, y: 1, width: size.width, height: 8), cornerRadius: 4)
                context.fill(track, with: .color(.separatorLine))
                guard known, fraction > 0 else { return }
                let width = size.width * fraction
                context.fill(
                    Path(roundedRect: .init(x: 0, y: 1, width: width, height: 8), cornerRadius: 4),
                    with: .color(.onSurface))
                if width >= 8 {
                    context.fill(
                        Path(ellipseIn: .init(x: width - 6, y: 3, width: 4, height: 4)),
                        with: .color(.sunny))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct FlyoutTransferPlot: View {
    let metric: Metric
    let series: Series

    var body: some View {
        Canvas { context, size in
            // Share the CPU plot's time window. Absent samples leave empty buckets, not zeroes.
            let count = 12
            var bins = Array(repeating: -1.0, count: count)
            for sample in series.entries {
                guard let value = metric.reading(sample), value.isFinite, value >= 0 else { continue }
                let index = min(count - 1, Int(series.fraction(sample) * CGFloat(count)))
                bins[index] = max(value, bins[index])
            }
            let peak = max(0.001, bins.max() ?? 0)
            let pitch = size.width / CGFloat(count)
            for (index, value) in bins.enumerated() where value >= 0 {
                let height = max(2.1, size.height * value / peak)
                let box = CGRect(
                    x: CGFloat(index) * pitch, y: size.height - height, width: pitch * 0.65, height: height)
                let color: Color = value == 0 ? .separatorLine : metric == .net ? .onSurface : .subtle
                context.fill(Path(roundedRect: box, cornerRadius: pitch * 0.325), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct FlyoutNetwork: View {
    let series: Series
    let perform: (StatusAction) -> Void

    private func speed(_ metric: Metric) -> some View {
        Button {
            perform(.metric(metric))
        } label: {
            HStack(alignment: .bottom, spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: metric == .net ? "arrow.down" : "arrow.up")
                            .font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                        Text(metric == .net ? "下载" : "上传").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.subtle)
                    FlyoutNumber(metric: metric, value: metric.reading(series.entries.last), size: 22)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                FlyoutTransferPlot(metric: metric, series: series)
                    .frame(minWidth: 24, maxWidth: 38).frame(height: 25).padding(.bottom, 4)
            }
            .padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading).frame(height: 68)
        }
        .buttonStyle(FlyoutPress(background: .clear, bordered: false))
        .help("查看" + metric.title + "详情")
    }

    var body: some View {
        HStack(spacing: 8) {
            speed(.net)
            speed(.upload)
        }
        .overlay { Rectangle().fill(Color.separatorLine).frame(width: 1, height: 35).allowsHitTesting(false) }
        .background(Color.cardBase, in: .rect(cornerRadius: 16))
    }
}

private struct FlyoutControls: View {
    let mode: DockMode
    let perform: (StatusAction) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var selection

    private func switcher(_ target: DockMode, title: String, symbol: String) -> some View {
        let selected = mode == target
        return Button {
            perform(target == .top ? .toggleNotch : .toggleFloating)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity).frame(height: 29)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10).fill(Color.sunny)
                        .matchedGeometryEffect(id: "placement", in: selection)
                }
            }
        }
        .buttonStyle(FlyoutPress(background: .clear, radius: 10, bordered: false))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help((selected ? "隐藏" : "显示") + title + "面板")
    }

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 2) {
                switcher(.top, title: "刘海", symbol: "macbook")
                switcher(.floating, title: "悬浮窗", symbol: "macwindow.on.rectangle")
            }
            .padding(3).background(Color.cardBase, in: .rect(cornerRadius: 13))
            .animation(reduce ? nil : .snappy(duration: 0.21), value: mode)
            Button {
                perform(.open)
            } label: {
                HStack(spacing: 9) {
                    Text("打开主窗口")
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                }
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.cardBase)
                .frame(width: 127, height: 35)
            }
            .buttonStyle(FlyoutPress(background: .onSurface, radius: 13))
        }
    }
}
