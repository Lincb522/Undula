import SwiftUI

/// The layers settle once when a sheet opens. The face always stays readable.
private struct MemoryBadge: View {
    let symbol: String?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var separated = false

    var body: some View {
        let spread = reduce || separated
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.onSurface)
                .rotationEffect(.degrees(spread ? -12 : 0))
                .offset(x: spread ? -4 : 0, y: spread ? -2 : 0)
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.sunny)
                .overlay {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 17, weight: .bold))
                    } else {
                        PulseMark().frame(width: 28, height: 28)
                    }
                }
                .offset(x: spread ? 3 : 0, y: spread ? 2 : 0)
        }
        .frame(width: 36, height: 36)
        .frame(width: 48, height: 48)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduce else { return }
            withAnimation(.spring(duration: 0.38, bounce: 0.18)) { separated = true }
        }
    }
}

private struct MemoryRows<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .background(Color.canvasBase, in: .rect(cornerRadius: 14))
    }
}

struct MemoryConfirmation: View {
    let plan: CleanupRequest
    let cleaner: MemoryCleaner
    let confirm: (CleanupRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var includeSystem = SystemCacheEngine.available
    @State private var includeLocal = true

    private var selection: CleanupRequest? {
        if case .combined = plan {
            return CleanupRequest.selected(system: includeSystem, local: includeLocal)
        }
        return plan
    }

    private var applications: [MemoryApplication] {
        if case .quit(let apps) = plan { return apps }
        return []
    }

    private var canConfirm: Bool {
        guard !cleaner.busy, let selection else { return false }
        if case .local = selection { return true }
        if selection.isSystemCache { return SystemCacheEngine.available }
        return !cleaner.loading && !applications.isEmpty && Set(applications.map(\.id)) == cleaner.selected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                MemoryBadge(symbol: plan.isSystemCache ? "lock.shield" : applications.isEmpty ? nil : "arrow.up.right")
                Text(plan.question).font(.system(size: 20, weight: .semibold))
            }
            if !applications.isEmpty {
                MemoryRows(maxHeight: 180) {
                    VStack(spacing: 0) {
                        ForEach(applications) { app in
                            HStack(spacing: 10) {
                                if let icon = app.icon {
                                    Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                                        .accessibilityHidden(true)
                                }
                                SingleLineText(app.name).fontWeight(.medium)
                                Spacer(minLength: 6)
                                Text("PID \(String(app.id.pid))")
                                    .foregroundStyle(Color.subtle).monospacedDigit().fixedSize()
                            }
                            .frame(minHeight: 36)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            if case .combined = plan {
                VStack(spacing: 0) {
                    option("系统文件缓存", SystemCacheEngine.available
                           ? "需管理员授权。下次读取文件可能稍慢。"
                           : "macOS 的缓存工具不可用。", checked: $includeSystem, symbol: "lock.shield")
                        .disabled(!SystemCacheEngine.available)
                    Color.separatorLine.frame(height: 1)
                    option("Undula 闲置内存", "释放本应用的闲置内存和进程列表缓存。", checked: $includeLocal, symbol: "memorychip")
                }
                .padding(.horizontal, 14).background(Color.canvasBase, in: .rect(cornerRadius: 15))
            }
            Text(plan.explanation)
                .font(.system(size: 14)).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            if case .systemCache = plan {
                Label(SystemCacheEngine.available ? "仅本次操作，由系统验证管理员身份。" : "这台 Mac 上的系统工具不可用。", systemImage: "lock.shield")
                    .foregroundStyle(Color.subtle)
            } else if case .local = plan {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").accessibilityHidden(true)
                    Text("系统缓存由 macOS 按需回收。")
                }
                .foregroundStyle(Color.subtle)
            }
            HStack(spacing: 10) {
                Spacer()
                Button { dismiss() } label: {
                    Text("取消").font(.system(size: 13.5, weight: .medium)).frame(width: 86, height: 40)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(SoftPress()).keyboardShortcut(.cancelAction)
                Button(selection?.action ?? "清理") {
                    guard canConfirm, let selection else { return }
                    confirm(selection)
                }.buttonStyle(FileAction()).disabled(!canConfirm)
            }
            .padding(.top, 6)
        }
        .font(.system(size: 13)).lineLimit(nil).minimumScaleFactor(1)
        .padding(26).frame(width: 424)
        .foregroundStyle(Color.onSurface).background(Color.cardBase)
        .environment(\.colorScheme, .light)
    }

    private func option(_ title: String, _ subtitle: String, checked: Binding<Bool>, symbol: String) -> some View {
        Toggle(isOn: checked) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 21)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(UndulaSwitch(showLabel: true)).frame(minHeight: 66)
    }
}

struct MemoryResultView: View {
    let report: MemoryReport
    @State private var showingCode = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var symbol: String? {
        if report.system != nil { return "lock.shield" }
        if report.errorDetail != nil { return "lock" }
        if report.cache == nil { return "arrow.up.right" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                MemoryBadge(symbol: symbol)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(!report.applications.isEmpty ? "应用退出结果" : "内存清理结果")
                        Spacer()
                        Text(report.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                    }
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
                    Text(report.summary)
                        .font(.system(size: 19, weight: .semibold)).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let system = report.system {
                if system == .completed {
                    readingComparison
                    if let released = report.releasedBytes {
                        HStack {
                            Text("Undula 自身释放")
                            Spacer()
                            Text(RAMSize.text(released)).fontWeight(.semibold).monospacedDigit()
                        }
                    }
                    if report.cache != nil && report.releasedBytes == nil {
                        message("Undula 自身的内存释放量未确认。")
                    }
                    message("清理的是文件缓存。应用仍在运行，整机已用内存可能不降。前后读数包含自然波动。")
                } else {
                    message(system.explanation)
                }
                if let detail = report.errorDetail { errorDetails(detail) }
            } else if let detail = report.errorDetail {
                message(report.cache?.status == KERN_NO_ACCESS
                    ? "macOS 拒绝了本次回收请求。可单独清理 \(AppBrand.name)，也可在保存工作后退出不再使用的应用。"
                    : "清理请求未完成。请先保存工作，再退出不需要的应用。")
                errorDetails(detail)
            } else if !report.applications.isEmpty {
                applicationResults
                if report.applications.contains(where: { $0.state == .exited }) { readingComparison }
                if report.applications.contains(where: { $0.state == .waiting }) {
                    message("部分应用尚未退出。若出现保存提示，请在对应应用中处理。")
                }
            } else if let bytes = report.releasedBytes {
                if bytes > 0 {
                    if let before = report.localBefore, let after = report.localAfter {
                        HStack(spacing: 8) {
                            Text("\(AppBrand.name) 占用").foregroundStyle(Color.subtle)
                            Spacer()
                            Text(RAMSize.text(before))
                            Image(systemName: "arrow.right").foregroundStyle(Color.subtle)
                            Text(RAMSize.text(after)).fontWeight(.medium)
                        }
                        .monospacedDigit().padding(13)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 12))
                    }
                    message("释放量由 \(AppBrand.name) 的内存分配器报告。应用运行时会继续使用内存，占用变化可能与释放量不同。")
                } else {
                    message("\(AppBrand.name) 暂时没有可释放的闲置内存，无需重复清理。")
                }
            } else {
                message("未收到有效的内存读数，无法计算本次释放量。")
            }
        }
        .font(.system(size: 13))
        // This popover may be presented from a single-line status label.
        .lineLimit(nil).minimumScaleFactor(1)
        .padding(22).frame(width: 394)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Color.onSurface).background(Color.cardBase)
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder private var readingComparison: some View {
        if let a = report.before, let b = report.after {
            VStack(spacing: 10) {
                HStack {
                    Text("整机读数")
                    Spacer()
                    Text("操作前").frame(width: 90, alignment: .trailing)
                    Text("操作后").frame(width: 102, alignment: .trailing)
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                comparison("文件驻留", a.fileBackedBytes, b.fileBackedBytes)
                comparison("已用内存", a.usedBytes, b.usedBytes)
                comparison("交换空间", a.swapUsedBytes, b.swapUsedBytes)
            }
            .padding(14).background(Color.canvasBase, in: .rect(cornerRadius: 13))
        } else {
            message("缺少清理前或清理后的整机读数。")
        }
    }

    private func comparison(_ label: String, _ a: UInt64?, _ b: UInt64?) -> some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer()
            Text(RAMSize.text(a)).frame(width: 90, alignment: .trailing)
            Text(RAMSize.text(b)).fontWeight(.semibold).frame(width: 102, alignment: .trailing)
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.83)
    }

    private func message(_ text: String) -> some View {
        Text(text).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func errorDetails(_ detail: String) -> some View {
        Button {
            withAnimation(reduce ? nil : .smooth(duration: 0.18)) { showingCode.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(showingCode ? 90 : 0))
                Text("技术详情")
                Spacer()
                if showingCode {
                    Text(detail).font(.system(size: 12, design: .monospaced)).transition(.opacity)
                }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
            .padding(.horizontal, 12).frame(height: 34)
            .background(Color.canvasBase, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(SoftPress())
        .accessibilityValue(showingCode ? detail : "已折叠")
    }

    private var applicationResults: some View {
        MemoryRows(maxHeight: 150) {
            VStack(spacing: 0) {
                ForEach(report.applications) { item in
                    HStack {
                        SingleLineText(item.name)
                            .help("\(item.name) · PID \(String(item.id.pid))")
                        Spacer()
                        Text(item.state.rawValue).foregroundStyle(Color.subtle).fixedSize()
                    }
                    .frame(height: 30)
                }
            }
            .padding(.horizontal, 12)
        }
    }
}
