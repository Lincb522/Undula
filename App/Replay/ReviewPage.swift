import SwiftUI

private enum ReviewMode: String, CaseIterable, Identifiable {
    case system = "系统"
    case hardware = "硬件"
    case transfer = "传输"
    var id: Self { self }
    var metrics: [Metric] {
        switch self {
        case .system: [.cpu, .ram, .net, .watts]
        case .hardware: [.gpu, .temperature, .read, .write]
        case .transfer: [.net, .upload, .read, .write]
        }
    }
}

private func stamp(_ date: Date) -> String {
    date.formatted(
        .dateTime.locale(Locale(identifier: "zh_CN")).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .second(.twoDigits))
}

private struct ReplayTrace: Identifiable {
    let id: Metric
    let peak: Int?
    let runs: [[CGPoint]]
    let floor: Double
    let scale: Double
    static func make(_ metric: Metric, _ clip: ReviewClip) -> Self {
        let values = clip.samples.compactMap { metric.reading($0) }.filter(\.isFinite)
        let top = values.max() ?? 0
        let bottom = values.min() ?? 0
        let floor = metric == .ram ? max(0, bottom - 0.20) : 0
        let high: Double
        switch metric {
        case .cpu, .gpu: high = 100
        case .ram: high = top + 0.20
        case .temperature: high = max(90, top + 3)
        default: high = max(0.001, top * 1.12)
        }
        let scale = max(0.001, high - floor)
        var runs = [[CGPoint]]()
        var run = [CGPoint]()
        var previous: Date?
        for s in clip.samples {
            let n = metric.reading(s)
            let breakHere = s.beginsSampling || (previous.map { s.date.timeIntervalSince($0) > 7.5 } ?? false)
            if breakHere || n?.isFinite != true {
                if !run.isEmpty {
                    runs.append(run)
                    run = []
                }
            }
            if let n, n.isFinite {
                run.append(CGPoint(x: clip.fraction(s.date), y: 1 - (n - floor) / scale))
            }
            previous = s.date
        }
        if !run.isEmpty { runs.append(run) }
        return Self(id: metric, peak: clip.peak(metric), runs: runs, floor: floor, scale: scale)
    }
}

private struct Track: View {
    let trace: ReplayTrace
    let x: Double
    let value: Double?
    let primary: Bool

    var body: some View {
        Canvas { ctx, size in
            let height = size.height - 14
            let width = size.width
            func project(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * width, y: 7 + p.y * height) }
            let ink = primary ? Color.goldLine : .onSurface
            let wash = primary ? Color.sunny.opacity(0.65) : Color.onSurface.opacity(0.15)
            for run in trace.runs {
                guard let first = run.first else { continue }
                var curve = Path()
                var prev = project(first)
                curve.move(to: prev)
                if run.count == 1 {
                    ctx.fill(
                        Path(ellipseIn: .init(x: prev.x - 1.6, y: prev.y - 1.6, width: 3.2, height: 3.2)),
                        with: .color(ink))
                }
                for p in run.dropFirst() {
                    let pt = project(p)
                    let mid = (prev.x + pt.x) * 0.5
                    if trace.id == .watts || trace.id == .temperature {
                        curve.addLine(to: CGPoint(x: pt.x, y: prev.y))
                        curve.addLine(to: pt)
                    } else {
                        curve.addCurve(
                            to: pt, control1: CGPoint(x: mid, y: prev.y), control2: CGPoint(x: mid, y: pt.y))
                    }
                    prev = pt
                }
                var shadow = curve
                shadow.addLine(to: CGPoint(x: prev.x, y: height + 7))
                shadow.addLine(to: CGPoint(x: project(first).x, y: height + 7))
                shadow.closeSubpath()
                ctx.fill(
                    shadow,
                    with: .linearGradient(
                        Gradient(colors: [wash, wash.opacity(0.06)]), startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: height + 7)))
                ctx.stroke(
                    curve, with: .color(ink), style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            }
            if let value, value.isFinite {
                let center = project(CGPoint(x: x, y: 1 - (value - trace.floor) / trace.scale))
                let dot = Path(ellipseIn: CGRect(x: center.x - 4.8, y: center.y - 4.8, width: 9.6, height: 9.6))
                ctx.fill(dot, with: .color(.sunny))
                ctx.stroke(dot, with: .color(.onSurface), lineWidth: 2)
            }
        }
        .overlay {
            if trace.runs.isEmpty {
                Text("这段时间未采集").font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
        }
        .frame(height: 56)
    }
}

struct ReviewPage: View {
    let model: Monitor
    let clip: ReviewClip
    private let tracks: [ReviewMode: [ReplayTrace]]
    @State private var mode = ReviewMode.system
    @State private var cursor: Int
    @State private var left: Int
    @State private var right: Int
    @State private var playing = false
    @State private var saved = false
    @State private var failed = false
    @State private var confirmOldest = false
    @Namespace private var modeSelector
    @Environment(\.accessibilityReduceMotion) private var reduce

    init(model: Monitor, clip: ReviewClip) {
        self.model = model
        self.clip = clip
        _cursor = State(initialValue: clip.markers.last?.index ?? clip.peak(.cpu) ?? 0)
        _left = State(initialValue: 0)
        _right = State(initialValue: clip.samples.count - 1)
        tracks = Dictionary(
            uniqueKeysWithValues: ReviewMode.allCases.map { mode in
                (mode, mode.metrics.map { ReplayTrace.make($0, clip) })
            })
    }

    private var selected: MachineSample { clip.samples[cursor] }
    private var x: Double { clip.fraction(selected.date) }
    private var visibleTracks: [ReplayTrace] { tracks[mode] ?? [] }
    private var subrange: Bool { left != 0 || right != clip.samples.count - 1 }

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 0) {
                controls.frame(height: 36)
                Spacer()
                graph
                Spacer()
                transport
            }
            .padding(24).frame(width: 564, height: 468).modifier(SurfaceStyle())
            VStack(spacing: 16) {
                peaks
                selection
            }
        }
        .font(.system(size: 13, weight: .medium))
        .task(id: playing) {
            guard playing else { return }
            while playing && !Task.isCancelled {
                guard cursor < right else {
                    playing = false
                    return
                }
                let current = cursor
                let dt = clip.samples[current + 1].date.timeIntervalSince(clip.samples[current].date)
                // Four times normal speed. Skip inactive gaps without inserting fake samples.
                do { try await Task.sleep(for: .seconds(min(1.25, max(0.05, dt / 4)))) } catch { return }
                guard playing, !Task.isCancelled, cursor == current, current < right else { return }
                cursor = current + 1
            }
        }
        .alert("保存后将替换最早一份记录", isPresented: $confirmOldest) {
            Button("取消", role: .cancel) {}
            Button("保存", role: .destructive) { save() }
        } message: {
            Text("本机最多保留 30 份性能摘要。")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Image(systemName: "gobackward").font(.system(size: 18, weight: .semibold))
            SingleLineText(clip.title).font(.system(size: 17, weight: .semibold))
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(ReviewMode.allCases) { option in
                    Button {
                        withAnimation(reduce ? nil : .snappy(duration: 0.2)) { mode = option }
                    } label: {
                        Text(option.rawValue)
                            .font(.system(size: 12.5, weight: mode == option ? .semibold : .medium))
                            .foregroundStyle(mode == option ? Color.onSurface : .subtle)
                            .frame(width: 52, height: 28)
                            .background {
                                if mode == option {
                                    RoundedRectangle(cornerRadius: 9).fill(Color.white)
                                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "mode", in: modeSelector)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(mode == option ? .isSelected : [])
                }
            }
            .buttonStyle(SoftPress()).padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 12))
            .fixedSize()
        }
    }

    private var graph: some View {
        VStack(spacing: 7) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleTracks) { trace in
                        let metric = trace.id
                        let display = metric.display(metric.reading(selected))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(metric.short).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.subtle)
                            HStack(alignment: .lastTextBaseline, spacing: 3) {
                                Text(display.number).font(.value(23))
                                Text(display.unit).font(.value(11.5)).foregroundStyle(Color.subtle)
                            }
                            .lineLimit(1).minimumScaleFactor(0.64)
                        }
                        .frame(width: 99, height: 71, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(metric.title + " " + metric.value(metric.reading(selected)))
                    }
                }
                GeometryReader { box in
                    let w = box.size.width
                    let a = w * clip.fraction(clip.samples[left].date)
                    let b = w * clip.fraction(clip.samples[right].date)
                    ZStack(alignment: .leading) {
                        ForEach(0...4, id: \.self) { i in
                            Rectangle().fill(Color.separatorLine.opacity(0.80)).frame(width: 0.65)
                                .offset(x: w * Double(i) / 4)
                        }
                        Rectangle().fill(Color.sunny.opacity(0.24)).frame(width: 13).offset(x: x * w - 6.5)
                        Rectangle().fill(Color.goldLine).frame(width: 1.2).offset(x: x * w - 0.6)
                        VStack(spacing: 0) {
                            ForEach(visibleTracks) { trace in
                                Track(
                                    trace: trace, x: x, value: trace.id.reading(selected),
                                    primary: trace.id == visibleTracks.first?.id
                                )
                                .frame(height: 71)
                            }
                        }
                        if subrange {
                            Rectangle().fill(Color.white.opacity(0.72)).frame(width: a)
                            Rectangle().fill(Color.white.opacity(0.72)).frame(width: max(0, w - b)).offset(x: b)
                        }
                        ForEach(clip.markers) { marker in
                            Circle().fill(Color.sunny).strokeBorder(Color.onSurface, lineWidth: 1)
                                .frame(width: 7, height: 7)
                                .position(x: clip.fraction(clip.samples[marker.index].date) * w, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard w > 0 else { return }
                                seek(clip.closest(value.location.x / w))
                            }
                    )
                    .help("点击或拖动，四条曲线同步定位")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("同步时间线")
                    .accessibilityValue(stamp(selected.date))
                    .accessibilityAdjustableAction { d in seek(cursor + (d == .increment ? 1 : -1)) }
                }
                .frame(height: 284)
            }
            HStack(spacing: 16) {
                Text("采样时间").frame(width: 99, alignment: .leading)
                HStack {
                    Text(stamp(clip.start))
                    Spacer()
                    Text(stamp(clip.end))
                }
                .overlay { Text(stamp(clip.start.addingTimeInterval(clip.duration / 2))) }
            }
            .font(.value(11.5)).foregroundStyle(Color.subtle)
        }
    }
    private func seek(_ value: Int) {
        playing = false
        cursor = max(0, min(clip.samples.count - 1, value))
    }
    private var transport: some View {
        HStack(spacing: 9) {
            Button {
                if !playing && (cursor >= right || cursor < left) { cursor = left }
                playing.toggle()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold)).frame(width: 36, height: 36)
                    .foregroundStyle(.white).background(Color.onSurface, in: Circle())
            }
            .accessibilityLabel(playing ? "暂停回放" : "四倍速回放")
            Text("4×").font(.value(12)).foregroundStyle(Color.subtle)
            Button {
                seek(cursor - 1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 22, height: 29)
            }
            .accessibilityLabel("上一帧").keyboardShortcut(.leftArrow, modifiers: []).disabled(cursor == 0)
            Text(stamp(selected.date)).font(.value(17)).monospacedDigit().fixedSize()
            Button {
                seek(cursor + 1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 22, height: 29)
            }
            .accessibilityLabel("下一帧").keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(cursor == clip.samples.count - 1)
            Spacer(minLength: 0)
            if !clip.markers.isEmpty {
                Menu {
                    ForEach(clip.markers) { marker in
                        Button(stamp(clip.samples[marker.index].date) + "  " + marker.signal.rawValue) {
                            seek(marker.index)
                        }
                    }
                } label: {
                    Label("\(clip.markers.count) 处变化", systemImage: "flag.fill")
                }
                .menuStyle(.borderlessButton).fixedSize()
            } else {
                Text("压力" + selected.pressure + "   ·   热状态" + selected.thermal).font(.system(size: 12))
                    .foregroundStyle(Color.subtle)
            }
        }
        .buttonStyle(SoftPress()).lineLimit(1)
    }

    private var peaks: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("定位峰值").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("\(clip.samples.count) 个样本").font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
            .padding(.bottom, 12)
            ForEach(visibleTracks) { row in
                let entry = row.peak.map { clip.samples[$0] }
                let active = row.peak == cursor
                Button {
                    if let peak = row.peak { seek(peak) }
                } label: {
                    HStack(spacing: 6) {
                        Text(row.id.short).frame(width: 34, alignment: .leading)
                        Text(entry.map { stamp($0.date) } ?? "未采集").font(.value(11.5)).foregroundStyle(Color.subtle)
                        Spacer(minLength: 0)
                        Text(row.id.value(row.id.reading(entry))).font(.value(14.5))
                        Image(systemName: "arrow.up.left").font(.system(size: 10.5, weight: .semibold))
                    }
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 10).frame(height: 34)
                    .background(active ? Color.sunny : .canvasBase.opacity(0.7), in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress()).disabled(entry == nil).padding(.vertical, 3)
            }
            Spacer(minLength: 5)
            if let hint = selected.loadHint, model.hintEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                    SingleLineText(hint.name)
                    Spacer(minLength: 2)
                    Text(String(format: "%.1f%%", hint.cpu)).monospacedDigit().fixedSize()
                }
                .font(.system(size: 12, weight: .medium))
                .help("附近采样中 CPU 最高的当前用户进程，单核满载为 100%。采于 " + stamp(hint.sampledAt))
            } else {
                Text(model.hintEnabled ? "附近没有可用的进程读数" : "点任一行同步查看其他指标")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
        }
        .padding(20).frame(width: 288, height: 258).modifier(SurfaceStyle())
    }

    private func save() {
        playing = false
        guard let result = clip.summary(left...right) else {
            failed = true
            return
        }
        saved = model.recorder.saveRetrospective(result)
        failed = !saved
    }
    private func setRange(_ side: Bool?) {
        playing = false
        if let side {
            if side { left = cursor } else { right = cursor }
        } else {
            left = 0
            right = clip.samples.count - 1
        }
        saved = false
        failed = false
    }

    private func edgeButton(leftEdge: Bool) -> some View {
        let disabled = leftEdge ? cursor >= right || cursor == left : cursor <= left || cursor == right
        return Button {
            setRange(leftEdge)
        } label: {
            Text(leftEdge ? "设为起点" : "设为终点").frame(maxWidth: .infinity, minHeight: 31)
                .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress()).disabled(disabled).opacity(disabled ? 0.4 : 1)
    }
    private var selection: some View {
        let start = clip.samples[left].date
        let end = clip.samples[right].date
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("截取片段").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("重置") { setRange(nil) }.disabled(!subrange).opacity(subrange ? 1 : 0.4)
            }
            Spacer()
            HStack {
                Text(stamp(start) + " – " + stamp(end)).font(.value(14.5))
                Spacer()
                Text(String(format: "%.0f 秒", end.timeIntervalSince(start))).foregroundStyle(Color.subtle)
            }
            Spacer()
            HStack(spacing: 8) {
                edgeButton(leftEdge: true)
                edgeButton(leftEdge: false)
            }
            .buttonStyle(.plain)
            Spacer()
            HStack(spacing: 8) {
                let count = clip.pairedCount(at: cursor, in: left...right)
                Button {
                    playing = false
                    withAnimation(reduce ? nil : .smooth(duration: 0.18)) {
                        model.quickPair = clip.comparison(at: cursor, in: left...right)
                    }
                } label: {
                    Text("前后对比").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14)
                        .frame(minHeight: 36).foregroundStyle(Color.onSurface)
                        .background(count >= 2 ? Color.sunny : .canvasBase, in: .rect(cornerRadius: 11))
                        .opacity(count >= 2 ? 1 : 0.52)
                }
                .disabled(count < 2).help(count < 2 ? "把游标移到片段中间，两侧至少各需两个连续样本" : "以游标为界，两侧各取 \(count) 个样本临时对比")
                Button {
                    if saved {
                        model.compareRecords()
                    } else if model.recorder.recent.count >= 30 {
                        confirmOldest = true
                    } else {
                        save()
                    }
                } label: {
                    Label(
                        saved ? "已保存 · 查看对比" : failed ? "缺少连续采样" : "保存摘要",
                        systemImage: saved ? "checkmark" : "tray.and.arrow.down"
                    )
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 36).foregroundStyle(saved ? Color.onSurface : .white)
                    .background(saved ? Color.sunny : .onSurface, in: .rect(cornerRadius: 11))
                }
                .help("保存当前区间的统计摘要，不保存逐秒数据或进程名")
            }
        }
        .buttonStyle(SoftPress()).padding(20).frame(width: 288, height: 194).modifier(SurfaceStyle())
    }
}
