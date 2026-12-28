import SwiftUI

struct HardwarePage: View {
    let model: Monitor
    @State private var selected: Metric?
    @State private var hovered: Metric?
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var sample: MachineSample? { model.latest }
    private var hw: HardwareReading { sample?.hardware ?? HardwareReading() }
    private var sensors: SensorSummary { sample?.sensors ?? SensorSummary() }

    var body: some View {
        ZStack {
            if model.hardwareMore {
                HardwareExtras(sample: sample)
            } else if let selected {
                MetricDetail(model: model, metric: selected, change: { self.selected = $0 }) {
                    withAnimation(reduce ? nil : .smooth(duration: 0.2)) { self.selected = nil }
                }
                .transition(.opacity.combined(with: .scale(scale: reduce ? 1 : 0.98)))
            } else {
                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        tile(.cpu) { cpu }
                        tile(.gpu) { gpu }
                    }
                    HStack(spacing: 16) {
                        tile(.read) { storage }
                        tile(.temperature) { thermal }
                    }
                }
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .onChange(of: model.hardwareMore) { selected = nil }
    }

    private func tile<Content: View>(_ metric: Metric, @ViewBuilder content: () -> Content) -> some View {
        Button {
            withAnimation(reduce ? nil : .smooth(duration: 0.22)) {
                selected = metric
                hovered = nil
            }
        } label: {
            content()
                .padding(.horizontal, 24).padding(.vertical, 21)
                .frame(width: 426, height: 226).modifier(SurfaceStyle(raised: hovered == metric))
                .offset(y: hovered == metric && !reduce ? -1.5 : 0)
        }
        .buttonStyle(SoftPress())
        .onHover { active in
            if active { hovered = metric } else if hovered == metric { hovered = nil }
        }
        .help("查看" + metric.title + "趋势")
        .animation(reduce ? nil : .easeOut(duration: 0.16), value: hovered == metric)
        .contextMenu {
            Button("在刘海和悬浮窗显示" + metric.title) { model.choose(metric) }
            if metric == .read {
                Button("在刘海和悬浮窗显示磁盘写入") { model.choose(.write) }
                Button("在刘海和悬浮窗显示磁盘可用空间") { model.choose(.disk) }
                Divider()
                Button("打开磁盘清理") {
                    model.cleanupMode = .disk
                    model.select(.cleanup)
                }
            }
            if metric == .temperature {
                Button("在刘海和悬浮窗显示整机功率") { model.choose(.watts) }
                Button("查看功率趋势") { selected = .watts }
            }
        }
    }

    private func heading(_ name: String, _ icon: String, _ detail: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 20, height: 20)
            Text(name).font(.system(size: 16, weight: .semibold)).fixedSize()
            Spacer()
            SingleLineText(detail, alignment: .trailing).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle).allowsHitTesting(false).help(detail)
            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.subtle).frame(width: 24, height: 24)
                .background(Color.canvasBase, in: Circle())
        }
        .frame(height: 25)
    }

    private var cpu: some View {
        // SwiftUI can finish drawing an outgoing tile after hardware sampling stops.
        // Capture one reading for the whole tile, including its deferred ForEach children.
        let snapshot = hw
        let count = snapshot.cores.isEmpty ? snapshot.coreTypes.count : snapshot.cores.count
        return VStack(alignment: .leading, spacing: 0) {
            heading("CPU 核心", "cpu", count > 0 ? "\(count) 核" : "")
            Spacer()
            HStack(alignment: .lastTextBaseline) {
                ValueText(metric: .cpu, number: sample?.cpu, size: 38)
                Spacer()
                ForEach(["E", "P", "S"], id: \.self) { group in
                    if let mean = groupMean(group, in: snapshot) {
                        HStack(spacing: 5) {
                            Circle().fill(coreColor(group)).frame(width: 8, height: 8)
                            Text(group + " 核  " + Metric.cpu.value(mean)).font(.value(13))
                        }
                        .padding(.leading, 6)
                    }
                }
            }
            Spacer()
            if snapshot.cores.isEmpty {
                Text("等待核心采样").foregroundStyle(Color.subtle).frame(height: 82)
            } else {
                HStack(alignment: .bottom, spacing: snapshot.cores.count > 16 ? 3 : 7) {
                    ForEach(Array(snapshot.cores.enumerated()), id: \.offset) { i, load in
                        let group = snapshot.coreTypes.indices.contains(i) ? snapshot.coreTypes[i] : ""
                        VStack(spacing: 6) {
                            GeometryReader { box in
                                RoundedRectangle(cornerRadius: 6).fill(Color.canvasBase)
                                    .overlay(alignment: .bottom) {
                                        RoundedRectangle(cornerRadius: 6).fill(coreColor(group))
                                            .frame(height: max(1, box.size.height * load / 100))
                                    }
                            }
                            if snapshot.cores.count <= 16 {
                                Text(String(format: "%.0f", load)).font(.value(11.5)).foregroundStyle(Color.subtle)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(group) 核 \(i + 1)  " + Metric.cpu.value(load))
                    }
                }
                .frame(height: 83)
            }
        }
    }

    private func coreColor(_ group: String) -> Color {
        switch group {
        case "E": return .sunny
        case "S": return .subtle
        default: return .onSurface
        }
    }

    private func groupMean(_ type: String, in snapshot: HardwareReading) -> Double? {
        let values = zip(snapshot.coreTypes, snapshot.cores).filter { $0.0 == type }.map(\.1)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private var gpu: some View {
        let series = Series(.gpu, history: model.history, limit: model.span)
        return VStack(alignment: .leading, spacing: 0) {
            heading(
                "GPU", "square.grid.3x3",
                [hw.gpuName, hw.gpuCores.map { "\($0) 核" }].compactMap { $0 }.joined(separator: "  ·  "))
            Spacer()
            HStack(alignment: .lastTextBaseline, spacing: 15) {
                ValueText(metric: .gpu, number: hw.gpuPercent, size: 38).foregroundStyle(Color.onSurface)
                Spacer()
                Text("渲染  " + Metric.gpu.value(hw.rendererPercent))
                Text("分块  " + Metric.gpu.value(hw.tilerPercent))
            }
            .font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.subtle)
            Spacer()
            InkPlot(
                segments: series.segments, end: series.end, span: series.span, ceiling: 100, cursor: nil,
                stepped: false, compact: true, accent: true
            )
            .frame(height: 83).padding(.horizontal, -4)
            .overlay { if hw.gpuPercent == nil { Text("暂无图形处理器读数").foregroundStyle(Color.subtle) } }
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("内置磁盘", "internaldrive", "可用  " + Metric.disk.value(hw.diskAvailableGB))
            Spacer()
            HStack(spacing: 12) {
                speed("读取", .read, hw.readMB)
                Color.separatorLine.frame(width: 1, height: 48)
                speed("写入", .write, hw.writeMB).padding(.leading, 13)
            }
            Spacer()
            GeometryReader { g in
                if let total = hw.diskTotalGB, let used = hw.diskUsedGB {
                    Capsule().fill(Color.canvasBase)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.onSurface).frame(width: g.size.width * used / total)
                        }
                }
            }
            .frame(height: 10)
            HStack {
                Text("启动卷已用  " + Metric.disk.value(hw.diskUsedGB))
                Spacer()
                Text("共  " + Metric.disk.value(hw.diskTotalGB))
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle).padding(.top, 10)
        }
    }
    private func speed(_ label: String, _ metric: Metric, _ mb: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
            ValueText(metric: metric, number: mb, size: 30)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thermal: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("温度与功率", "thermometer.medium", "热状态" + (sample?.thermal ?? "—"))
            Spacer()
            HStack(spacing: 12) {
                zone("CPU 热区", sensors.cpuMean)
                Color.separatorLine.frame(width: 1, height: 48)
                zone("GPU 热区", sensors.gpuMean).padding(.leading, 13)
            }
            Spacer()
            Color.separatorLine.frame(height: 1)
            HStack(spacing: 6) {
                Image(systemName: "fan")
                Text(sensors.fanless ? "无风扇" : sensors.rpm.max().map { "\($0) RPM" } ?? "—")
                Spacer()
                Image(systemName: "bolt")
                Text("整机  " + Metric.watts.value(sample?.systemWatts))
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle).padding(.top, 13)
        }
    }
    private func zone(_ label: String, _ temperature: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
            ValueText(metric: .temperature, number: temperature, size: 34)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
