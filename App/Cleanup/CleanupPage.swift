import AppKit
import SwiftUI

struct CleanupPage: View {
    let model: Monitor
    let size: CGSize
    private var store: CleaningStore { model.cleanup }
    @State private var confirm = false
    @State private var details = false
    @State private var request: CleanupRequest?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var ageBar
    @Namespace private var modeBar

    var body: some View {
        let headerHeight: CGFloat = 108
        let gap: CGFloat = 16
        let bodySize = CGSize(width: size.width, height: size.height - headerHeight - gap)
        VStack(spacing: gap) {
            HStack(spacing: 12) {
                modeSwitch
                Color.separatorLine.frame(width: 1, height: 42)
                switch model.cleanupMode {
                case .memory:
                    MemoryCleanupHeader(model: model) { request = $0 }
                case .mole:
                    MoleHeader(store: store.mole, diskBusy: store.diskBusy)
                case .disk:
                    diskHeader
                        .disabled(store.mole.running)
                }
            }
            .padding(.horizontal, 24).frame(width: size.width, height: headerHeight)
            .background(CleanupSurface())
            Group {
                switch model.cleanupMode {
                case .memory:
                    MemoryWorkspace(model: model, size: bodySize) { request = .quit(model.memoryCleaner.picked) }
                case .mole:
                    MoleWorkspace(store: store.mole, diskBusy: store.diskBusy, size: bodySize)
                case .disk:
                    VStack(spacing: 0) {
                        if store.scanned { results } else { categories }
                    }
                    .padding(.horizontal, 25).frame(width: bodySize.width, height: bodySize.height)
                    .background(CleanupSurface())
                    .disabled(store.mole.running)
                }
            }
            .transition(.opacity.combined(with: .offset(y: reduce ? 0 : 3)))
        }
        .frame(width: size.width, height: size.height)
        .buttonStyle(SoftPress()).font(.system(size: 13))
        .foregroundStyle(Color.onSurface).tint(.onSurface).environment(\.colorScheme, .light)
        .sheet(item: $request) { plan in
            MemoryConfirmation(plan: plan, cleaner: model.memoryCleaner) { confirmed in
                request = nil
                // Authorization can outlive this page. Recheck when memory is actually released.
                model.memoryCleaner.start(confirmed) { [weak model = model] in
                    guard let model, model.feature == .cleanup, model.presentation == .page else { return nil }
                    return model.tasks
                }
            }
        }
        .alert("将 \(store.confirmed.count) 个文件移到废纸篓？", isPresented: $confirm) {
            Button("取消", role: .cancel) { store.confirmed = [] }
            Button("移到废纸篓", role: .destructive) { store.trash() }
        } message: {
            let groups = CleanKind.allCases.filter { kind in store.confirmed.contains { $0.kind == kind } }
                .map(\.rawValue).joined(separator: "、")
            let root =
                store.confirmed.contains { $0.kind == .builds }
                ? store.buildDirectory.map { "\n自选构建目录  " + $0.path + "\n" } ?? "" : ""
            let chrome = store.confirmed.contains { $0.kind == .caches && RecognizedCache.requiresChromeClosed($0.relative) }
            let warning = chrome ? "Chrome 运行时会跳过它的缓存。" : ""
            Text("\(groups)，共 \(store.bytes(store.confirmed.reduce(0){$0+$1.size}))。\(root)请先结束相关构建任务。\(warning)已变化的文件会跳过。")
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach(CleanupMode.allCases) { mode in
                let active = model.cleanupMode == mode
                let running = switch mode {
                case .memory: model.memoryCleaner.busy
                case .disk: store.diskBusy
                case .mole: store.mole.running
                }
                Button {
                    withAnimation(reduce ? nil : .smooth(duration: 0.23)) { model.cleanupMode = mode }
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.onSurface : Color.subtle)
                        .fixedSize().frame(width: mode == .mole ? 84 : 74, height: 36)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white)
                                    .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: modeBar)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if running { Circle().fill(Color.sunny).frame(width: 7, height: 7).padding(4) }
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(4).background(Color.canvasBase, in: .rect(cornerRadius: 14))
    }

    private var diskHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                if store.scanned {
                    Text(store.bytes(store.total))
                        .font(.value(24)).monospacedDigit().fixedSize()
                } else {
                    Text(store.diskBusy ? "正在检查" : "扫描范围")
                        .font(.system(size: 17, weight: .bold)).fixedSize()
                }
                let status = store.mole.running ? "请等待 Mole 完成" : store.status
                SingleLineText(status).font(.system(size: 12))
                    .foregroundStyle(Color.subtle).help(status)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if store.diskBusy {
                ProgressView().controlSize(.small)
                Button("取消") { store.cancel() }.buttonStyle(FileAction())
            } else {
                Text("早于").foregroundStyle(Color.subtle).fixedSize()
                ageChoices
                Button(store.scanned ? "重新扫描" : "开始扫描") { store.scan() }.buttonStyle(FileAction())
            }
        }
    }

    private var ageChoices: some View {
        HStack(spacing: 2) {
            ForEach([1, 7, 30, 90, 180], id: \.self) { n in
                let chosen = n == store.days
                Button {
                    if !chosen { store.changeDays(n) }
                } label: {
                    Text("\(n) 天").font(.system(size: 12.5, weight: chosen ? .semibold : .medium))
                        .fixedSize().frame(width: n < 10 ? 35 : n < 100 ? 40 : 48, height: 32)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: 9).fill(Color.sunny)
                                    .matchedGeometryEffect(id: "days", in: ageBar)
                            }
                        }
                }
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .help("仅查看修改和访问都早于 \(n) 天的文件")
            }
        }
        .padding(4).background(Color.canvasBase, in: .rect(cornerRadius: 12))
        .fixedSize().animation(reduce ? nil : .smooth(duration: 0.2), value: store.days)
    }

    private func chooseBuildDirectory() {
        guard !store.running else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.prompt = "选择目录"
        picker.message = "选择 DerivedData 根目录，或含 info.plist 和构建日志的单个工程构建目录。仅本次清理使用。"
        if let selected = store.buildDirectory { picker.directoryURL = selected }
        if picker.runModal() == .OK, let url = picker.url { store.chooseBuildDirectory(url) }
    }

    private var buildScope: some View {
        HStack(spacing: 10) {
            if store.buildDirectory != nil {
                Button("恢复默认") { store.restoreBuildDirectory() }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 11).frame(height: 32)
                    .background(Color.canvasBase, in: .rect(cornerRadius: 10))
            }
            Button(action: chooseBuildDirectory) {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text(store.buildDirectory == nil ? "选择目录" : "更换目录")
                }
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 13).frame(height: 32)
                .background(Color.sunny, in: .rect(cornerRadius: 10))
            }
            .help("可选择 DerivedData 或单个工程的构建目录")
        }
        .fixedSize().disabled(store.running).opacity(store.running ? 0.55 : 1)
    }

    private var categories: some View {
        VStack(spacing: 0) {
            ForEach(CleanKind.allCases) { kind in
                let inspecting = store.diskBusy && !store.scanned && store.scanningKind == kind
                HStack(spacing: 16) {
                    StorageIcon(kind: kind).frame(width: 48, height: 48).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 9) {
                            Text(kind.rawValue).font(.system(size: 15, weight: .semibold)).fixedSize()
                            if kind == .builds {
                                Text(store.buildDirectory == nil ? "自动查找" : "自选 · 仅本次运行")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.subtle).fixedSize()
                            }
                        }
                        let path = kind == .builds
                            ? store.buildDirectory?.path ?? "从默认目录和本机索引查找编译中间文件"
                            : "~/Library/" + kind.folder
                        SingleLineText(path).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                    }
                    Spacer(minLength: 0)
                    if inspecting {
                        Label("正在扫描", systemImage: "viewfinder")
                            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                            .padding(.horizontal, 13).frame(height: 32)
                            .background(Color.sunny, in: .rect(cornerRadius: 10))
                    } else if kind == .builds {
                        buildScope
                    } else {
                        Text(kind == .logs ? "诊断和历史日志" : "临时文件与缓存数据")
                            .font(.system(size: 13)).foregroundStyle(Color.subtle).fixedSize()
                    }
                }
                .frame(maxHeight: .infinity)
                Color.separatorLine.frame(height: 1).padding(.leading, kind == .builds ? 0 : 64)
            }
            HStack(spacing: 8) {
                if store.diskBusy && !store.scanned {
                    scanProgress
                } else if let notice = store.folderNotice {
                    Image(systemName: "exclamationmark.triangle")
                    SingleLineText(notice).foregroundStyle(Color.onSurface)
                } else {
                    Image(systemName: "info.circle")
                    Text("扫描不会改动文件。勾选后可移到废纸篓，清空废纸篓后才会释放空间。")
                }
                Spacer()
            }
            .font(.system(size: 12)).foregroundStyle(Color.subtle).frame(height: 52)
        }
    }

    private var scanProgress: some View {
        HStack(spacing: 14) {
            Circle().fill(Color.sunny).frame(width: 8, height: 8)
            Text("已检查").foregroundStyle(Color.subtle)
            Text("\(store.checked) 项").fontWeight(.semibold)
            Color.separatorLine.frame(width: 1, height: 14)
            Text("符合条件").foregroundStyle(Color.subtle)
            Text("\(store.hits) 项").fontWeight(.semibold)
            Color.separatorLine.frame(width: 1, height: 14)
            Text("构建目录").foregroundStyle(Color.subtle)
            Text("\(store.buildCount) 个").fontWeight(.semibold)
        }
        .font(.system(size: 13)).monospacedDigit().fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var results: some View {
        let subset = store.visible
        let selected = store.picked
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                filterButton(nil, title: "全部")
                ForEach(CleanKind.allCases) { kind in
                    let label = kind.rawValue + (kind == .builds && store.buildDirectory != nil ? " · 自选" : "")
                    filterButton(kind, title: "\(label)  \(store.categories[kind]?.count ?? 0)")
                }
                Spacer(minLength: 0)
                Button {
                    store.reset()
                } label: {
                    Label("修改范围", systemImage: "chevron.backward")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 11).frame(height: 31)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
                .fixedSize().help(store.buildDirectory?.path ?? "返回选择扫描目录，清除当前勾选")
                if !subset.isEmpty {
                    let full = store.selected.count >= subset.count && subset.allSatisfy { store.selected.contains($0.id) }
                    Button(full ? "取消本组" : "选择本组") {
                        let ids = subset.map(\.id)
                        if full { store.selected.subtract(ids) } else { store.selected.formUnion(ids) }
                    }
                    .fontWeight(.medium).fixedSize()
                }
            }
            .disabled(store.running).frame(height: 59)
            Color.separatorLine.frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(subset) { item in
                        fileRow(item)
                            .overlay(alignment: .bottom) {
                                Color.separatorLine.frame(height: 1).padding(.leading, 32)
                            }
                    }
                }
            }
            .disabled(store.running)
            .overlay { if subset.isEmpty { emptyResults } }
            Color.separatorLine.frame(height: 1)
            HStack(spacing: 18) {
                Text("已选 \(selected.count) 项   ·   \(store.bytes(selected.reduce(0){$0+$1.size}))")
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                Button { details.toggle() } label: {
                    Label("扫描详情", systemImage: store.errors.isEmpty ? "list.bullet.rectangle" : "exclamationmark.triangle")
                        .font(.system(size: 12.5, weight: .medium)).fixedSize()
                        .padding(.horizontal, 12).frame(height: 31)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
                .popover(isPresented: $details) { scanDetails }
                Spacer()
                Button("全部取消") { store.selected = [] }.buttonStyle(.plain)
                    .disabled(selected.isEmpty || store.running)
                Button("移到废纸篓") {
                    store.confirmed = selected
                    confirm = true
                }
                .buttonStyle(FileAction()).disabled(selected.isEmpty || store.running)
            }
            .frame(height: 67)
        }
    }

    private var emptyResults: some View {
        VStack(spacing: 12) {
            StorageIcon(kind: store.filter ?? .caches).frame(width: 48, height: 48)
                .accessibilityHidden(true)
            SingleLineText(store.folderNotice ?? store.emptyMessage, alignment: .center)
                .font(.system(size: 14, weight: .medium))
            if store.filter == .builds && store.buildCount == 0 {
                Button("选择构建目录") { chooseBuildDirectory() }
                    .buttonStyle(FileAction())
            } else if store.days > 1 && store.checked > 0 {
                Button("扫描早于 1 天的文件") { store.changeDays(1) }
                    .buttonStyle(FileAction())
            }
        }
        .disabled(store.running)
    }

    private var scanDetails: some View {
        let lines = store.issues
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("扫描详情").font(.system(size: 17, weight: .bold))
                Spacer()
                Text("早于 \(store.days) 天").foregroundStyle(Color.subtle)
            }
            if !lines.isEmpty {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { index in
                            Text(verbatim: SingleLineText.inline(lines[index]))
                                .fixedSize().frame(height: 32).textSelection(.enabled)
                        }
                    }
                    .frame(minWidth: 448, alignment: .leading)
                    .padding(.bottom, 14)
                }
                .frame(height: min(270, 14 + 32 * CGFloat(lines.count)))
            } else {
                scanProgress
            }
        }
        .font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.onSurface)
        .frame(width: 468).padding(20)
    }

    private func fileRow(_ item: StaleFile) -> some View {
        let checked = store.selected.contains(item.id)
        return HStack(spacing: 12) {
            Button {
                if checked { store.selected.remove(item.id) } else { store.selected.insert(item.id) }
            } label: {
                RoundedRectangle(cornerRadius: 5)
                    .fill(checked ? Color.sunny : Color.cardBase)
                    .overlay {
                        if checked {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        } else {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.subtle.opacity(0.45))
                        }
                    }
                    .frame(width: 17, height: 17).frame(width: 22, height: 32)
            }
            .accessibilityLabel("选择 " + item.url.lastPathComponent)
            .accessibilityAddTraits(checked ? .isSelected : [])
            VStack(alignment: .leading, spacing: 3) {
                SingleLineText(item.url.lastPathComponent)
                SingleLineText(item.relative).font(.system(size: 11.5)).foregroundStyle(Color.subtle)
            }
            .help(item.url.path).frame(maxWidth: .infinity, alignment: .leading)
            Text(item.modified, format: .dateTime.year().month().day())
                .font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
            Text(store.bytes(item.size)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 95, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 25, height: 28)
            }
            .help("在访达中显示").accessibilityLabel("在访达中显示")
        }
        .padding(.trailing, 7).frame(height: 52)
    }

    private func filterButton(_ kind: CleanKind?, title: String) -> some View {
        let active = store.filter == kind
        return Button {
            store.filter = kind
        } label: {
            Text(title).fontWeight(active ? .semibold : .regular)
                .foregroundStyle(active ? Color.onSurface : Color.subtle)
                .padding(.horizontal, 12).frame(height: 31)
                .background(active ? Color.sunny : Color.clear, in: .rect(cornerRadius: 10))
                .lineLimit(1).minimumScaleFactor(0.88)
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct FileAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold))
            .lineLimit(1).fixedSize()
            .frame(minWidth: 72).padding(.horizontal, 17).frame(height: 40)
            .foregroundStyle(Color.cardBase)
            .background(enabled ? Color.onSurface : Color.subtle.opacity(0.65), in: .rect(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.74 : 1).contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct CleanupSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.cardBase)
            .shadow(color: .black.opacity(0.035), radius: 7, y: 3)
    }
}

private struct StorageIcon: View {
    let kind: CleanKind

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 48, y: size.height / 48)
            func tile(
                _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ color: Color
            ) {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
            }
            tile(0, 0, 48, 48, 14, .canvasBase)
            switch kind {
            case .logs:
                context.translateBy(x: 21, y: 24)
                context.rotate(by: .degrees(-11))
                tile(-10, -13, 21, 26, 4, .sunny)
                context.rotate(by: .degrees(11))
                context.translateBy(x: -21, y: -24)
                tile(16, 11, 21, 27, 4, .onSurface)
                tile(20, 17, 8, 2.2, 1.1, .sunny)
                tile(20, 23, 13, 1.6, 0.8, .cardBase)
                tile(20, 28, 11, 1.6, 0.8, .cardBase)
            case .caches:
                tile(10, 24, 28, 12, 4, .onSurface)
                tile(10, 11, 28, 11, 4, .sunny)
                tile(15, 15.5, 10, 2, 1, .onSurface)
                tile(15, 29, 10, 2, 1, .cardBase)
                tile(30, 28.5, 3, 3, 1.5, .sunny)
            case .builds:
                tile(9, 12, 30, 25, 5, .onSurface)
                tile(13, 16, 3, 3, 1.5, .sunny)
                tile(18, 16, 3, 3, 1.5, .sunny)
                var code = Path()
                code.addLines([.init(x: 18, y: 23), .init(x: 14, y: 27), .init(x: 18, y: 31)])
                code.addLines([.init(x: 30, y: 23), .init(x: 34, y: 27), .init(x: 30, y: 31)])
                code.move(to: .init(x: 22, y: 31))
                code.addLine(to: .init(x: 26, y: 23))
                context.stroke(
                    code, with: .color(.cardBase), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
