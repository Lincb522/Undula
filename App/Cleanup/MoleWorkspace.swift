import AppKit
import SwiftUI

struct MoleHeader: View {
    let store: MoleStore
    let diskBusy: Bool
    @State private var showingIssues = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if store.phase == .ready || store.phase == .moving {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("预览").fontWeight(.medium)
                        Text(store.bytes(store.total)).font(.value(22))
                        Text("可选").foregroundStyle(Color.subtle).padding(.leading, 6)
                        Text(store.bytes(store.eligibleBytes)).font(.value(17))
                    }
                    .monospacedDigit().fixedSize()
                    .help("预览包含只读项目。可选部分经确认后由 Undula 移到废纸篓。")
                } else {
                    Text("Mole 1.78.0").font(.value(19)).fixedSize()
                }
                let status = diskBusy ? "请等待磁盘清理完成" :
                    (store.phase == .ready || store.phase == .moving ? store.status : "按 Mole 规则扫描，不受磁盘清理的天数限制。")
                SingleLineText(status).font(.system(size: 12)).foregroundStyle(Color.subtle).help(status)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !store.issues.isEmpty {
                Button { showingIssues.toggle() } label: {
                    Label("详情", systemImage: "list.bullet.rectangle")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
                .fixedSize().accessibilityLabel("查看 Mole 扫描详情")
                .popover(isPresented: $showingIssues) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("扫描详情").font(.system(size: 17, weight: .bold))
                        ScrollView([.horizontal, .vertical]) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(store.issues.indices, id: \.self) { index in
                                    Text(verbatim: SingleLineText.inline(store.issues[index]))
                                        .fixedSize().frame(height: 30).textSelection(.enabled)
                                }
                            }
                            .padding(.bottom, 14)
                        }
                        .frame(height: min(270, CGFloat(store.issues.count) * 30 + 14))
                    }
                    .frame(width: 446, alignment: .leading).padding(20)
                }
            }
            if store.running {
                Button("取消") { store.cancel() }.buttonStyle(FileAction())
            } else {
                Button(store.phase == .idle ? "开始深扫" : "重新深扫") { store.scan() }
                    .buttonStyle(FileAction()).disabled(diskBusy)
            }
        }
    }
}

struct MoleWorkspace: View {
    let store: MoleStore
    let diskBusy: Bool
    let size: CGSize
    @State private var filter: Filter?
    @State private var pending: Batch?

    private enum Filter: Hashable {
        case all, eligible, readOnly, category(String)

        var title: String {
            switch self {
            case .all: "全部"
            case .eligible: "可选择"
            case .readOnly: "仅查看"
            case .category(let name): name
            }
        }
    }

    // Keep the confirmation bound to what was displayed, even if the store changes.
    private struct Batch: Identifiable {
        let id = UUID()
        let items: [MoleItem]
    }

    var body: some View {
        Group {
            if store.phase == .ready || store.phase == .moving {
                results
            } else {
                preview
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: store.phase) {
            if store.phase == .scanning { filter = nil }
        }
        .sheet(item: $pending) { batch in
            confirmation(batch.items)
        }
    }

    private var preview: some View {
        VStack(spacing: 12) {
            MoleFolder(scanning: store.phase == .scanning)
                .padding(.bottom, 9)
            switch store.phase {
            case .idle:
                Text("应用缓存、浏览器、开发工具、模拟器和日志")
                    .font(.system(size: 18, weight: .semibold))
                Text("扫描后可逐项勾选，带锁的项目只显示占用。")
                    .foregroundStyle(Color.subtle)
            case .failed:
                Text("深扫未完成").font(.system(size: 18, weight: .semibold))
                SingleLineText(store.status, alignment: .center).foregroundStyle(Color.subtle)
            default:
                SingleLineText(store.status, alignment: .center)
                    .font(.system(size: 18, weight: .semibold))
                MoleElapsed()
            }
        }
        .padding(.horizontal, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CleanupSurface())
    }

    private var results: some View {
        let groups = Dictionary(grouping: store.items, by: \.category)
        let sizes = groups.mapValues { $0.reduce(Int64(0)) { $0 + $1.size } }
        let names = sizes.keys.sorted {
            let a = sizes[$0] ?? 0, b = sizes[$1] ?? 0
            return a == b ? $0 < $1 : a > b
        }
        let requested = filter ?? (store.eligibleBytes > 0 ? .eligible : .all)
        let active: Filter = if case .category(let key) = requested, groups[key] == nil { .all } else { requested }
        let items: [MoleItem] = switch active {
        case .all: store.items
        case .eligible: store.items.filter { $0.reason == nil }
        case .readOnly: store.items.filter { $0.reason != nil }
        case .category(let name): groups[name] ?? []
        }

        return HStack(spacing: 16) {
            VStack(spacing: 3) {
                category(.all, store.total, active)
                category(.eligible, store.eligibleBytes, active)
                category(.readOnly, store.total - store.eligibleBytes, active)
                Color.separatorLine.frame(height: 1).padding(.horizontal, 10).padding(.vertical, 8)
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(names, id: \.self) { name in
                            category(.category(name), sizes[name] ?? 0, active)
                        }
                    }
                    .padding(.trailing, 5)
                }
            }
            .padding(14).frame(width: 244, height: size.height)
            .background(CleanupSurface())
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(active.title).font(.system(size: 15, weight: .semibold)).fixedSize()
                    Text("\(items.count) 项").foregroundStyle(Color.subtle).monospacedDigit().fixedSize()
                    Spacer()
                    if active == .eligible {
                        Button {
                            filter = .all
                        } label: {
                            Label("查看全部 \(store.items.count) 项", systemImage: "list.bullet")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10).frame(height: 29)
                                .background(Color.canvasBase, in: .rect(cornerRadius: 9))
                        }.fixedSize()
                    } else {
                        Label("仅查看", systemImage: "lock")
                            .font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
                    }
                }
                .frame(height: 49)
                Color.separatorLine.frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            row(item).overlay(alignment: .bottom) {
                                Color.separatorLine.frame(height: 1).padding(.leading, 33)
                            }
                        }
                    }
                    .padding(.trailing, 9)
                }
                .id(active)
                .overlay {
                    if items.isEmpty {
                        Text(store.items.isEmpty ? "没有待处理的项目" : "没有\(active.title)的项目")
                            .foregroundStyle(Color.subtle)
                    }
                }
                Color.separatorLine.frame(height: 1)
                footer.frame(height: 63)
            }
            .padding(.horizontal, 20).frame(maxWidth: .infinity).frame(height: size.height)
            .background(CleanupSurface())
        }
    }

    private func category(_ key: Filter, _ size: Int64, _ active: Filter) -> some View {
        Button { filter = key } label: {
            HStack(spacing: 7) {
                SingleLineText(key.title).fontWeight(key == active ? .semibold : .medium)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                Text(store.bytes(size)).font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit().fixedSize()
                    .foregroundStyle(key == active ? Color.onSurface : Color.subtle)
            }
            .padding(.horizontal, 11).frame(height: 35)
            .background(key == active ? Color.sunny : Color.clear, in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(key == active ? .isSelected : [])
        .help(key.title)
    }

    private func row(_ item: MoleItem) -> some View {
        let selected = store.selected.contains(item.id)
        return HStack(spacing: 10) {
            if let reason = item.reason {
                Image(systemName: "lock").foregroundStyle(Color.subtle)
                    .frame(width: 23, height: 34).help(reason).accessibilityLabel("仅查看")
            } else {
                Button {
                    if selected { store.selected.remove(item.id) }
                    else { store.selected.insert(item.id) }
                } label: {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(selected ? Color.sunny : Color.cardBase)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            } else {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.subtle.opacity(0.5))
                            }
                        }
                        .frame(width: 17, height: 17).frame(width: 23, height: 34)
                }
                .accessibilityLabel("选择 " + item.name).accessibilityValue(item.path)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(store.running || diskBusy)
            }
            location(item)
            Text(store.bytes(item.size)).fontWeight(.medium).monospacedDigit().fixedSize()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 24, height: 32)
            }
            .accessibilityLabel("在访达中显示 " + item.name).help("在访达中显示")
        }
        .frame(height: 54)
    }

    private func location(_ item: MoleItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.isDirectory ? "folder.fill" : "doc")
                    .font(.system(size: 12)).accessibilityLabel(item.isDirectory ? "文件夹" : "文件")
                SingleLineText(item.name).fontWeight(.medium)
                if let reason = item.reason {
                    SingleLineText(reason).font(.system(size: 11.5))
                        .foregroundStyle(Color.subtle).frame(maxWidth: 165, alignment: .leading)
                        .help(reason)
                }
            }
            SingleLineText(item.path).font(.system(size: 11.5)).foregroundStyle(Color.subtle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(item.url.path)
    }

    private var footer: some View {
        let picked = store.picked
        return HStack(spacing: 15) {
            Text("已选 \(picked.count) 项   ·   \(store.bytes(picked.reduce(0) { $0 + $1.size }))")
                .fontWeight(.medium).monospacedDigit().fixedSize()
            Spacer()
            Button("全部取消") { store.selected = [] }.buttonStyle(.plain)
            Button("移到废纸篓") { pending = Batch(items: picked) }.buttonStyle(FileAction())
        }
        .disabled(store.running || diskBusy || picked.isEmpty)
    }

    private func confirmation(_ items: [MoleItem]) -> some View {
        let folders = items.filter(\.isDirectory).count
        return VStack(alignment: .leading, spacing: 16) {
            Text("将 \(items.count) 项移到废纸篓？").font(.system(size: 20, weight: .semibold))
            HStack {
                Text("\(folders) 个文件夹    \(items.count - folders) 个文件")
                Spacer()
                Text(store.bytes(items.reduce(0) { $0 + $1.size })).fontWeight(.semibold)
            }
            .monospacedDigit()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            location(item)
                            Text(store.bytes(item.size)).monospacedDigit().fixedSize()
                        }
                        .frame(height: 54)
                    }
                }
                .padding(.horizontal, 15)
            }
            .frame(height: min(216, CGFloat(items.count) * 54))
            .padding(.vertical, 5).background(Color.canvasBase, in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                Text("移动前会重新扫描一次，已变化的项目会跳过。")
                if folders > 0 { Text("所选文件夹及其中的内容会一起移走。") }
                Text("清空废纸篓后才会释放空间。")
            }
            .foregroundStyle(Color.subtle).fixedSize()
            HStack(spacing: 16) {
                Spacer()
                Button("取消") { pending = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftPress())
                Button("移到废纸篓", role: .destructive) {
                    guard !store.running, !diskBusy, items == store.picked else { return }
                    pending = nil
                    store.trash(items)
                }
                .buttonStyle(FileAction())
                .disabled(store.running || diskBusy || items != store.picked)
            }
        }
        .font(.system(size: 13)).padding(24).frame(width: 530)
        .foregroundStyle(Color.onSurface).background(Color.cardBase)
        .environment(\.colorScheme, .light)
    }
}

private struct MoleElapsed: View {
    @State private var started = Date()
    var body: some View {
        TimelineView(.periodic(from: started, by: 1)) { tick in
            let seconds = max(0, Int(tick.date.timeIntervalSince(started)))
            Text(String(format: "%02d:%02d   ·   只读扫描，可随时取消", seconds / 60, seconds % 60))
                .monospacedDigit().foregroundStyle(Color.subtle)
        }
    }
}

// Only the lens moves, and only for the lifetime of an active read.
private struct MoleFolder: View {
    let scanning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var moved = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.onSurface)
                .frame(width: 98, height: 68).rotationEffect(.degrees(-8))
                .offset(x: -4, y: -3)
            RoundedRectangle(cornerRadius: 7).fill(Color.separatorLine)
                .frame(width: 84, height: 58).offset(x: 1, y: -7)
            RoundedRectangle(cornerRadius: 7).fill(Color.cardBase)
                .frame(width: 82, height: 56).rotationEffect(.degrees(5)).offset(x: 5, y: -5)
            RoundedRectangle(cornerRadius: 12).fill(Color.sunny)
                .frame(width: 104, height: 56).offset(y: 10)
            Image(systemName: "magnifyingglass").font(.system(size: 42, weight: .bold))
                .background(Circle().fill(Color.cardBase).frame(width: 26, height: 26).offset(x: -5, y: -5))
                .offset(x: moved ? -22 : 31, y: moved ? -3 : 14)
                .animation(scanning && !reduce ? .easeInOut(duration: 1.35).repeatForever() : nil, value: moved)
        }
        .frame(width: 136, height: 96)
        .accessibilityHidden(true)
        .onChange(of: scanning && !reduce, initial: true) { moved = scanning && !reduce }
    }
}
