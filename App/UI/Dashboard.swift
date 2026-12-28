import AppKit
import SwiftUI

let mainWidth: CGFloat = 916
let mainHeight: CGFloat = 606

struct SessionCard: View {
    @Bindable var model: Monitor
    @State private var minutes: Int
    init(model: Monitor) {
        self.model = model
        _minutes = State(initialValue: model.prefs.recordMinutes)
    }
    @State private var clearHistory = false
    @State private var pendingDeletion: UUID?
    @State private var namingID: UUID?
    @State private var draftLabel = ""
    var body: some View {
        let recorder = model.recorder
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("性能记录").font(.system(size: 17, weight: .bold))
                Spacer()
                if recorder.active != nil {
                    Text(recorder.remaining).font(.system(size: 20, weight: .medium)).monospacedDigit()
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.reviewRecent()
                } label: {
                    Label("负载回看", systemImage: "gobackward")
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }
                .disabled(!model.canReview(from: Date().addingTimeInterval(-900), to: Date()))
                Button {
                    model.compareRecords()
                } label: {
                    Label("记录对比", systemImage: "rectangle.split.2x1")
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }
            }
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.onSurface).buttonStyle(SoftPress())
            if let r = recorder.active {
                SessionLine(record: r)
                SingleLineText(recorder.message).font(.callout).foregroundStyle(.secondary)
                Button("结束并保存") { recorder.end() }.buttonStyle(SessionButton())
            } else {
                HStack(spacing: 5) {
                    ForEach([5, 15, 30, 60], id: \.self) { duration in
                        Button {
                            minutes = duration
                        } label: {
                            Text("\(duration) 分钟").font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity).frame(height: 33)
                                .background(
                                    minutes == duration ? Color.sunny : Color.canvasBase,
                                    in: .rect(cornerRadius: 10))
                        }
                        .buttonStyle(SoftPress()).accessibilityAddTraits(minutes == duration ? .isSelected : [])
                    }
                }
                if #available(macOS 27.3, *) {
                    Toggle("在系统实时活动中显示", isOn: $model.liveEnabled).toggleStyle(.switch)
                }
                Button {
                    recorder.begin(minutes: minutes, live: model.liveEnabled)
                } label: {
                    Label("开始记录", systemImage: "record.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(SessionButton())
            }
            if !recorder.recent.isEmpty {
                Divider()
                HStack {
                    Text("最近记录").font(.headline)
                    Spacer()
                    Button("清除记录") { clearHistory = true }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(recorder.recent) { record in
                            HStack {
                                Text(record.start, format: .dateTime.month().day().hour().minute().second())
                                Spacer()
                                Text(
                                    "\(max(0,Int((record.finish ?? record.start).timeIntervalSince(record.start)))) 秒"
                                )
                                Button {
                                    draftLabel = record.label ?? ""
                                    namingID = record.id
                                } label: {
                                    Image(systemName: "pencil")
                                }
                                .buttonStyle(.plain).help("为这份记录命名").accessibilityLabel("修改记录名称")
                                Button {
                                    pendingDeletion = record.id
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain).help("删除此条记录").accessibilityLabel("删除此条记录")
                            }
                            .font(.callout).lineLimit(1).minimumScaleFactor(0.88)
                            if let label = record.label {
                                SingleLineText(label).font(.system(size: 12.5, weight: .semibold))
                            }
                            SessionLine(record: record)
                            Divider()
                        }
                    }
                }
                .frame(height: min(218, CGFloat(recorder.recent.count) * 104))
            } else if recorder.active == nil {
                Text("每秒采样一次，最多在本机保留 30 份摘要。").foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(20).frame(width: 368)
        .alert(
            "记录名称", isPresented: Binding(get: { namingID != nil }, set: { if !$0 { namingID = nil } }),
            presenting: namingID
        ) { id in
            TextField("例如 优化前的编译", text: $draftLabel)
            Button("取消", role: .cancel) {}
            Button("保存") { recorder.rename(id, to: draftLabel) }
                .disabled(draftLabel.trimmingCharacters(in: .whitespacesAndNewlines).count > 40)
        } message: { _ in
            Text("最多 40 个字符，留空可恢复默认名称。")
        }
        .alert(
            "删除这条性能记录？",
            isPresented: Binding(
                get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
            ), presenting: pendingDeletion
        ) { id in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { recorder.remove(id) }
        }
        .alert("清除本机的历史记录？", isPresented: $clearHistory) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { recorder.removeHistory() }
        }
    }
}
private struct SessionLine: View {
    let record: PerformanceRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("CPU 峰值  " + Metric.cpu.value(record.cpu))
                Spacer()
                Text("内存峰值  " + Metric.ram.value(record.ram))
                Spacer()
                Text("压力" + record.pressure)
            }
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            let system = record.systemEnergy?.wh != nil
            if let stats = system ? record.systemEnergy : record.batteryEnergy, let energy = stats.wh {
                HStack {
                    Text((system ? "整机估算  " : "电池放电  ") + String(format: "%.3f Wh", energy))
                    Spacer()
                    Text("平均 " + String(format: "%.1f W", stats.joules / stats.seconds))
                    Spacer()
                    Text("有效 \(Int(stats.seconds)) 秒")
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.86)
    }
}

private struct WindowSign: View {
    let attached: Bool
    var body: some View {
        ZStack(alignment: attached ? .top : .bottomTrailing) {
            RoundedRectangle(cornerRadius: 3.2).strokeBorder(lineWidth: 1.45).frame(width: 19, height: 14)
            if attached {
                UnevenRoundedRectangle(bottomLeadingRadius: 1.6, bottomTrailingRadius: 1.6)
                    .frame(width: 8, height: 4.5)
            } else {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.onSurface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.canvasBase, lineWidth: 1))
                    .frame(width: 11, height: 8).offset(x: 2, y: 1)
            }
        }
    }
}

private struct StatusFooter: View {
    let model: Monitor
    private static let processor: String = {
        var count = 0
        let key = "machdep.cpu.brand_string"
        guard sysctlbyname(key, nil, &count, nil, 0) == 0, (1...512).contains(count) else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: count)
        guard sysctlbyname(key, &buffer, &count, nil, 0) == 0 else { return "Mac" }
        return String(cString: buffer)
    }()
    var body: some View {
        let compact = model.feature == .overview
        HStack(spacing: compact ? 12 : 19) {
            HStack(spacing: 7) {
                Image(systemName: "laptopcomputer").font(.system(size: 14, weight: .medium))
                SingleLineText(compact && Self.processor.hasPrefix("Apple ") ? String(Self.processor.dropFirst(6)) : Self.processor)
                    .fontWeight(.semibold).foregroundStyle(Color.onSurface).help(Self.processor)
                if let sample = model.latest { Text("·  \(Int(sample.totalGB.rounded())) GB").fixedSize() }
            }
            ZStack(alignment: .leading) {
                if let sample = model.latest {
                    HStack(spacing: 19) {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                            Text("可用 " + Metric.disk.panelValue(sample.availableDiskGB))
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "thermometer.medium")
                            Text(compact ? sample.thermal : "热状态" + sample.thermal).help("热状态" + sample.thermal)
                        }
                    }
                    .opacity(model.overviewCursor.sample == nil ? 1 : 0)
                    .accessibilityHidden(model.overviewCursor.sample != nil)
                }
                if let sample = model.overviewCursor.sample {
                    HStack(spacing: 8) {
                        Text(sample.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit().fontWeight(.bold)
                            .padding(.horizontal, 10).frame(height: 26)
                            .foregroundStyle(Color.onSurface).background(Color.sunny, in: .capsule)
                        Text("松开回到实时")
                    }.fixedSize()
                }
            }
            .frame(minWidth: compact ? 160 : 216, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            if model.feature == .overview && model.overviewDetail == nil && model.prefs.ruler {
                OverviewRuler(model: model).frame(maxWidth: .infinity)
            } else { Spacer(minLength: 10) }
            if model.feature == .hardware {
                Button(model.hardwareMore ? "返回硬件概览" : "传感器、外设与时钟") {
                    withAnimation(model.reduce ? nil : .smooth(duration: 0.22)) { model.hardwareMore.toggle() }
                }
                .fontWeight(.semibold).foregroundStyle(Color.onSurface).buttonStyle(SoftPress())
                if !model.hardwareMore {
                    HistoryRange(minutes: Binding(get: { model.span / 60 }, set: { model.span = $0 * 60 }))
                }
            } else if model.feature == .overview {
                Button { model.openSnapshots() } label: {
                    Label("进程快照", systemImage: "square.on.square")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(model.snapshots.baseline == nil ? Color.cardBase : Color.sunny, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress()).foregroundStyle(Color.onSurface).fixedSize()
                .help("比较进程内存和磁盘写入  ⇧⌘M")
                Button {
                    model.reviewRecent()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gobackward").font(.system(size: 13, weight: .semibold))
                        Text(model.signal?.rawValue ?? "负载回看").fontWeight(.semibold)
                    }
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(model.signal == nil ? Color.cardBase : Color.sunny, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress()).foregroundStyle(Color.onSurface)
                .fixedSize().help("回看最近 15 分钟  ⌘J").accessibilityLabel("负载回看")
                .disabled(!model.canReview(from: Date().addingTimeInterval(-900), to: Date()))
                HistoryRange(minutes: Binding(get: { model.span / 60 }, set: { model.span = $0 * 60 }))
            } else if let sample = model.latest {
                Text("更新于 \(sample.date,format:.dateTime.hour().minute().second())").monospacedDigit()
            }
            if model.feature == .cleanup && model.canZoomWorkspace {
                WorkspaceWindowButton(title: "清理窗口", hint: "展开窗口，查看更多项目和路径",
                                      wide: model.workspaceWide, expand: { model.toggleWorkspaceWide() })
            }
        }
        .layoutPriority(1).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
        .lineLimit(1).padding(.horizontal, 6)
    }
}

struct DashboardToolbar: View {
    @Bindable var model: Monitor
    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 1) {
                Button {
                    model.action(model.mode == .top ? .hide : .attach)
                } label: {
                    WindowSign(attached: true).frame(width: 34, height: 32)
                        .opacity(model.mode == .top ? 1 : 0.56)
                }
                .accessibilityLabel("刘海面板").help("显示或隐藏刘海面板  ⌘2")
                Button {
                    model.action(model.mode == .floating ? .hide : .detach)
                } label: {
                    WindowSign(attached: false).frame(width: 34, height: 32)
                        .opacity(model.mode == .floating ? 1 : 0.56)
                }
                .accessibilityLabel("悬浮窗").help("显示或隐藏悬浮窗  ⌘3")
            }
            .buttonStyle(QuietButton()).padding(.horizontal, 3)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            Button {
                model.showRecord.toggle()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle().strokeBorder(Color.onSurface, lineWidth: 1.5).frame(width: 15, height: 15)
                        if model.start == nil {
                            Circle().fill(Color.onSurface).frame(width: 7, height: 7)
                        } else {
                            RoundedRectangle(cornerRadius: 2).fill(Color.onSurface).frame(width: 6, height: 6)
                        }
                    }
                    Text(model.start == nil ? "记录" : model.remaining).font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit().fixedSize()
                }
                // Reserve the full timer width so starting a recording never moves the page links.
                .frame(width: 78, height: 32)
                .background(model.start == nil ? Color.white : Color.sunny, in: .rect(cornerRadius: 11))
            }
            .buttonStyle(SoftPress()).help("性能记录与历史  ⌘R")
            .popover(isPresented: $model.showRecord, arrowEdge: .bottom) {
                SessionCard(model: model).buttonStyle(.automatic).foregroundStyle(.primary)
                    .environment(\.colorScheme, .light)
            }
            Button {
                if model.showOptions { model.closeSettings() } else { model.settings() }
            } label: {
                Image(systemName: model.showOptions ? "xmark" : "slider.horizontal.3")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 15, weight: .semibold)).frame(width: 32, height: 32)
                    .background(model.showOptions ? Color.sunny : Color.clear, in: .rect(cornerRadius: 11))
            }
            .buttonStyle(QuietButton()).help(model.showOptions ? "关闭设置" : "设置  ⌘,")
            .accessibilityLabel(model.showOptions ? "关闭设置" : "设置")
        }
    }
}

struct DashboardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.canvasBase)
    }
}
struct Dashboard: View {
    let model: Monitor
    var liveSize: CGSize? = nil
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let size = liveSize ?? model.canvasSize
        let width = size.width - 48
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                WindowControls(zoom: model.canZoomWorkspace ? { model.toggleWorkspaceWide() } : nil).frame(width: 62, height: 18)
                Button {
                    if model.showInsights { model.closeInsights() } else { model.openInsights() }
                } label: {
                    HStack(spacing: 5) {
                        PulseMark().frame(width: 25, height: 25)
                        Text(AppBrand.name).font(.system(size: 17.5, weight: .heavy)).tracking(-0.5).fixedSize()
                        Image(systemName: model.showInsights ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(Color.subtle)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(SoftPress()).help("引擎与洞察  ⌘I").accessibilityLabel("引擎与洞察")
                .padding(.leading, 15)
                Spacer()
                PagesBar(model: model, availableWidth: width)
                Spacer()
                DashboardToolbar(model: model).fixedSize(horizontal: true, vertical: false)
            }
            .frame(width: width, height: 75).background(WindowGrip())
            ZStack {
                if model.guideVisible {
                    GuideView(onFinish: { model.finishGuide() }, previewTime: model.signatureID == nil ? nil : 0, accessModel: model)
                        .id(model.signatureID != nil)
                        .transition(model.reduce ? .opacity : .opacity.combined(with: .offset(y: 12)))
                } else if model.showInsights {
                    InsightsPage(model: model)
                        .transition(model.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .topLeading)))
                } else if model.showOptions {
                    PreferenceCenter(model: model)
                        .transition(model.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.957, anchor: .topTrailing)))
                } else {
                    workspace(size: CGSize(width: width, height: size.height - 138))
                        .transition(model.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .frame(width: width, height: size.height - 138)
            Group {
                if model.guideVisible {
                    Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                } else if model.showInsights {
                    InsightsFooter(model: model)
                } else if model.showOptions {
                    PreferenceFooter(model: model)
                } else if model.inspecting { ReviewFooter(model: model) }
                else if model.feature == .tools { ToolFooter(model: model) }
                else { StatusFooter(model: model) }
            }
            .frame(width: width, height: 63)
        }
        .frame(width: size.width, height: size.height)
        .background { DashboardBackground() }
        .foregroundStyle(Color.onSurface).tint(.onSurface)
        .overlay {
            if let token = model.signatureID {
                SignaturePlayback(model: model).id(token).transition(.identity)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.black.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false) }
        .environment(\.colorScheme, .light)
    }

    private func workspace(size: CGSize) -> some View {
        ZStack {
            if model.feature == .xcode {
                XcodePage(
                    center: model.tasks,
                    review: { record in
                        if let interval = record.timeRange {
                            if BuildWindow.canReview(record, points: model.dayLog.points) {
                                model.openDay(range: interval)
                                return
                            }
                            model.review(
                                from: interval.lowerBound, to: interval.upperBound,
                                title: "Xcode · " + record.title)
                        }
                    },
                    canReview: { record in
                        guard let interval = record.timeRange else { return false }
                        _ = model.dayLog.revision
                        return BuildWindow.canReview(record, points: model.dayLog.points)
                            || model.canReview(from: interval.lowerBound, to: interval.upperBound)
                    }
                )
                .opacity(model.inspecting ? 0 : 1)
                .allowsHitTesting(!model.inspecting).accessibilityHidden(model.inspecting)
            }
            if model.comparing {
                RecordCompare(model: model).id(model.comparisonID)
                    .opacity(model.clip == nil ? 1 : 0).disabled(model.clip != nil)
                    .allowsHitTesting(model.clip == nil).accessibilityHidden(model.clip != nil)
            }
            if let clip = model.clip {
                ReviewPage(model: model, clip: clip).id(clip.id)
                    .opacity(model.quickPair == nil ? 1 : 0).disabled(model.quickPair != nil)
                    .allowsHitTesting(model.quickPair == nil).accessibilityHidden(model.quickPair != nil)
                if let pair = model.quickPair {
                    RecordCompare(model: model, instant: pair).transition(.opacity)
                }
            } else if !model.comparing {
                switch model.feature {
                case .overview: Overview(model: model)
                case .tools: ToolsPage(model: model)
                case .hardware: HardwarePage(model: model)
                case .usage:
                    UsagePage(store: model.usage, initialRhythm: model.rhythmLink != nil).id(model.rhythmLink)
                case .power:
                    if model.chargesVisible {
                        ChargeHistoryPage(journal: model.charges, power: ChargeStatus(model.latest?.powerDetails)) {
                            withAnimation(model.reduce ? nil : .smooth(duration: 0.2)) { model.chargesVisible = false }
                        }
                        .transition(.opacity)
                    } else {
                        PowerPage(sample: model.latest, history: model.history, target: model.charges.targetPercent) {
                            withAnimation(model.reduce ? nil : .smooth(duration: 0.2)) { model.chargesVisible = true }
                        }
                        .transition(.opacity)
                    }
                case .tasks:
                    TasksPage(center: model.tasks, wide: model.workspaceWide, treeInitially: model.prefs.taskTree,
                              dense: model.prefs.compactTasks, expand: { model.toggleWorkspaceWide() },
                              initialTarget: model.locatedTask, waitFor: { model.openRun(task: $0) })
                case .xcode: EmptyView()
                case .cleanup: CleanupPage(model: model, size: size)
                case .fans: FansPage(center: model.fans, windowVisible: model.windowVisible)
                }
            }
        }
    }
}

private struct SessionButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(Color.onSurface.opacity(configuration.isPressed ? 0.82 : 1), in: .rect(cornerRadius: 12))
    }
}
