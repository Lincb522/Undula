import SwiftUI

struct MemoryCleanupHeader: View {
    let model: Monitor
    let ask: (CleanupRequest) -> Void
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let cleaner = model.memoryCleaner
        let size = model.latest?.memoryDetails?.fileBackedBytes
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("文件驻留内存").font(.system(size: 14, weight: .semibold))
                    Text(RAMSize.text(size)).font(.value(23)).monospacedDigit()
                }
                .help("当前驻留在物理内存中的文件页，包括仍在使用的部分。不能全部清掉。")
                Group {
                    if let progress = cleaner.progress {
                        SingleLineText(progress)
                    } else if let report = cleaner.report {
                        Button { details = true } label: {
                            HStack(spacing: 5) {
                                SingleLineText(report.summary).allowsHitTesting(false)
                                Text("查看结果").fontWeight(.semibold).foregroundStyle(Color.onSurface).fixedSize()
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            }.contentShape(Rectangle())
                        }
                        .help(report.summary)
                    } else {
                        Text("含正在使用的文件，实际可清理量会更小。")
                    }
                }
                .foregroundStyle(Color.subtle).font(.system(size: 12))
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popover(isPresented: $details) {
                if let report = cleaner.report { MemoryResultView(report: report) }
            }
            Button { model.openSnapshots() } label: {
                Label("进程快照", systemImage: "square.on.square")
                    .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 12).frame(height: 40)
                    .background(Color.canvasBase, in: .rect(cornerRadius: 12))
            }
            .fixedSize().help("比较每个进程的内存变化和磁盘写入  ⇧⌘M")
            Button { ask(.combined) } label: {
                HStack(spacing: 8) {
                    if cleaner.busy {
                        ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                    } else {
                        Image(systemName: "sparkles").font(.system(size: 15))
                    }
                    Text(cleaner.busy ? "处理中" : "清理内存")
                }
            }
            .buttonStyle(FileAction()).fixedSize().disabled(cleaner.busy)
            .help("选择系统文件缓存或 Undula 的闲置内存")
        }
        .onChange(of: cleaner.report?.id) {
            if cleaner.report != nil { details = true }
        }
        .animation(reduce ? nil : .easeOut(duration: 0.16), value: cleaner.report?.id)
    }
}

struct MemoryWorkspace: View {
    let model: Monitor
    let size: CGSize
    let ask: () -> Void

    var body: some View {
        let summaryWidth = 332 + max(0, size.width - 868) * 0.30
        let extraHeight = max(0, size.height - 344)
        HStack(spacing: 16) {
            VStack(spacing: 0) {
                MemoryComposition(sample: model.latest)
                if extraHeight >= 100 {
                    MemoryUsageHistory(model: model)
                        .frame(height: min(194, extraHeight))
                }
            }
            .padding(.horizontal, 24)
            .frame(width: summaryWidth, height: size.height)
            .background(CleanupSurface())
            MemoryAppList(cleaner: model.memoryCleaner, ask: ask)
                .padding(.horizontal, 22)
                .frame(width: size.width - summaryWidth - 16, height: size.height)
                .background(CleanupSurface())
        }
    }
}

private struct MemoryUsageHistory: View {
    let model: Monitor

    var body: some View {
        let series = Series(.ram, history: model.history, limit: 300)
        VStack(spacing: 8) {
            HStack {
                Text("近 5 分钟").fontWeight(.medium)
                Spacer()
                Text("峰值  " + Metric.ram.value(series.maximum))
                    .monospacedDigit().foregroundStyle(Color.subtle)
            }
            .fixedSize(horizontal: false, vertical: true)
            if series.maximum != nil {
                InkPlot(segments: series.segments, end: series.end, span: 300, ceiling: series.ceiling,
                        cursor: nil, stepped: false, accent: true)
                    .accessibilityLabel("近 5 分钟已用内存")
            } else {
                Text("等待内存采样").foregroundStyle(Color.subtle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 12.5))
        .padding(14)
        .background(Color.canvasBase, in: .rect(cornerRadius: 14))
        .padding(.bottom, 20)
    }
}

private struct MemoryComposition: View {
    let sample: MachineSample?
    private var reading: MemoryReading? { sample?.memoryDetails }
    private let shades = [Color.onSurface, Color.sunny, Color(white: 0.68)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("已用内存").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("压力" + (sample?.pressure ?? "未知"))
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).frame(height: 25)
                    .background(
                        ["警告", "严重"].contains(sample?.pressure ?? "") ? Color.sunny : Color.canvasBase,
                        in: Capsule()
                    )
                    .help("内存压力反映系统满足当前内存需求的能力。")
            }
            .frame(height: 58)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Metric.ram.string(sample?.memoryGB)).font(.value(43))
                    .monospacedDigit().kerning(-1.1)
                Text("GB").font(.value(19))
                if let sample {
                    Text("/  \(Int(sample.totalGB.rounded())) GB")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.subtle)
                }
            }
            .frame(height: 63).lineLimit(1).minimumScaleFactor(0.76)
            distribution.frame(height: 18).padding(.top, 4).padding(.bottom, 13)
            breakdown("应用内存", reading?.appBytes, shades[0])
            breakdown("联动内存", reading?.wiredBytes, shades[1])
                .help("系统使用的常驻物理内存。")
            breakdown("已压缩", reading?.compressedBytes, shades[2])
            Color.separatorLine.frame(height: 1).padding(.vertical, 10)
            HStack {
                Text("已用交换空间").foregroundStyle(Color.subtle)
                Spacer()
                Text(RAMSize.text(reading?.swapUsedBytes)).monospacedDigit().fontWeight(.medium)
            }
            .help("交换空间占用启动磁盘，未计入上方的物理内存。")
            .frame(height: 50)
            .padding(.bottom, 6)
        }
    }

    private var distribution: some View {
        GeometryReader { geo in
            let parts = [reading?.appBytes ?? 0, reading?.wiredBytes ?? 0, reading?.compressedBytes ?? 0]
            let total = max(Double(reading?.totalBytes ?? 0), 1)
            ZStack(alignment: .leading) {
                Color.canvasBase
                HStack(spacing: 0) {
                    ForEach(parts.indices, id: \.self) { i in
                        let width = geo.size.width * Double(parts[i]) / total
                        shades[i].frame(width: width)
                            .overlay(alignment: .trailing) { Color.cardBase.frame(width: min(2, width)) }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .accessibilityHidden(true)
    }

    private func breakdown(_ label: String, _ bytes: UInt64?, _ tint: Color) -> some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 3).fill(tint).frame(width: 10, height: 10)
            Text(label)
            Spacer()
            Text(RAMSize.text(bytes)).monospacedDigit().fontWeight(.medium)
        }
        .frame(minHeight: 37, maxHeight: .infinity)
    }
}

private struct MemoryAppList: View {
    let cleaner: MemoryCleaner
    let ask: () -> Void
    @State private var hovered: RunningID?
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("可退出的应用").font(.system(size: 15, weight: .semibold))
                Text("\(cleaner.rows.count)").font(.value(14)).foregroundStyle(Color.subtle)
                Spacer()
                Text("主进程占用").font(.system(size: 12)).foregroundStyle(Color.subtle)
                    .help("按主进程内存占用排序，不含辅助进程。应用退出后的实际变化可能不同。")
                Button {
                    Task { await cleaner.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28).background(Color.canvasBase, in: Circle())
                }
                .help("刷新应用列表").accessibilityLabel("刷新应用列表")
                .disabled(cleaner.busy || cleaner.loading)
            }
            .frame(height: 58)
            Color.separatorLine.frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(cleaner.rows) { item in
                        row(item)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if cleaner.loading {
                    ProgressView().controlSize(.small)
                } else if cleaner.rows.isEmpty {
                    Text(cleaner.listFailed ? "无法读取应用，请刷新重试。" : "暂无可选择的应用")
                        .foregroundStyle(Color.subtle)
                }
            }
            .disabled(cleaner.busy || cleaner.loading)
            Color.separatorLine.frame(height: 1)
            HStack(spacing: 11) {
                if cleaner.selected.isEmpty {
                    Text("要减少应用占用，可勾选后退出。")
                        .foregroundStyle(Color.subtle).font(.system(size: 12))
                } else {
                    Text("已选 \(cleaner.selected.count) 个 · " + RAMSize.text(cleaner.picked.reduce(0) { $0 + $1.bytes }))
                        .fontWeight(.medium).monospacedDigit()
                        .help("所选应用主进程当前占用的内存，不代表实际释放量。")
                    Button("取消选择") { cleaner.deselect() }.foregroundStyle(Color.subtle).fixedSize()
                }
                Spacer()
                Button("退出所选应用", action: ask)
                    .buttonStyle(FileAction()).disabled(cleaner.selected.isEmpty)
                    .help("查看已选应用，确认后再请求退出")
            }
            .lineLimit(1).frame(height: 67)
            .disabled(cleaner.busy || cleaner.loading)
        }
        .task { await cleaner.refresh() }
        .onDisappear { if !cleaner.busy { cleaner.deselect() } }
    }

    private func row(_ item: MemoryApplication) -> some View {
        let checked = cleaner.selected.contains(item.id)
        return Button {
            withAnimation(reduce ? nil : .smooth(duration: 0.16)) { cleaner.toggle(item.id) }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(checked ? Color.sunny : Color.cardBase)
                    .overlay {
                        if checked {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        } else {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.subtle.opacity(0.45))
                        }
                    }
                    .frame(width: 17, height: 17)
                if let icon = item.icon {
                    Image(nsImage: icon).renderingMode(.original).resizable().interpolation(.high)
                        .frame(width: 28, height: 28)
                        
                        .accessibilityHidden(true)
                }
                SingleLineText(item.name).fontWeight(.medium).allowsHitTesting(false)
                Text(String(item.id.pid)).font(.system(size: 11.5)).foregroundStyle(Color.subtle).fixedSize()
                Spacer()
                Text(RAMSize.text(item.bytes)).font(.value(14)).monospacedDigit().fixedSize()
            }
            .padding(.leading, 5).padding(.trailing, 8).frame(height: 43.5)
            .background(
                hovered == item.id ? Color.canvasBase.opacity(0.75) : Color.clear, in: .rect(cornerRadius: 10)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in if over { hovered = item.id } else if hovered == item.id { hovered = nil } }
        .help(item.name)
        .accessibilityLabel("选择 \(item.name)，进程 \(item.id.pid)，主进程占用 \(RAMSize.text(item.bytes))")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
