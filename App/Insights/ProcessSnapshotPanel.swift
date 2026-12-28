import SwiftUI

/// The baseline survives navigation but is never persisted. The second endpoint
/// advances only while this panel is visible, or on an explicit refresh.
struct ProcessSnapshotPanel: View {
    let model: Monitor
    @State private var query = ""
    @State private var sort = Order.change
    @State private var confirmReset = false
    private var store: ProcessSnapshots { model.snapshots }
    private var running: Bool { model.windowVisible && !model.snapshotsPaused && model.showInsights && model.insightTab == .snapshots }

    enum Order: String, CaseIterable, Identifiable {
        case change = "内存变化", growth = "只看增长", write = "磁盘写入", started = "新启动", ended = "已退出"
        var id: Self { self }

        func filter(_ rows: [ProcessSnapshots.Change], query: String) -> [ProcessSnapshots.Change] {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = term.isEmpty ? rows : rows.filter {
                $0.name.localizedCaseInsensitiveContains(term) || String($0.id.pid).contains(term)
            }
            switch self {
            case .change: return found
            case .growth: return found.filter { ($0.delta ?? 0) > 0 }
            case .write: return found.filter { $0.writtenBytes != nil }.sorted { ($0.writtenBytes ?? 0) > ($1.writtenBytes ?? 0) }
            case .started: return found.filter { $0.kind == .started }
            case .ended: return found.filter { $0.kind == .ended }
            }
        }
    }

    var body: some View {
        HStack(spacing: 22) {
            summary.frame(width: 211)
            VStack(spacing: 0) {
                filters
                Spacer().frame(height: 12)
                table
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 816, height: 335)
        .task(id: running) {
            guard running else { return }
            while !Task.isCancelled {
                await store.sample()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .alert("从现在重新对比？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重新开始") {
                Task {
                    await store.sample(reset: true)
                    if store.error == nil { model.snapshotsPaused = false }
                }
            }
        } message: { Text("会用当前读数替换原来的起点。") }
    }

    private var summary: some View {
        let before = store.baseline
        let after = store.latest
        let change = Self.difference(before?.usedBytes, after?.usedBytes)
        return VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("整机内存变化").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "square.on.square").font(.system(size: 15, weight: .bold))
                }
                Spacer()
                Text(Self.signed(change))
                    .font(.value(32)).tracking(-0.9).monospacedDigit().lineLimit(1).minimumScaleFactor(0.73)
                Spacer()
                endpoint("起点", before)
                Color.onSurface.opacity(0.15).frame(height: 1)
                endpoint(model.snapshotsPaused ? "快照" : "现在", after)
            }
            .padding(16).frame(height: 179)
            .background(Color.sunny, in: .rect(cornerRadius: 17))
            VStack(spacing: 9) {
                HStack {
                    Image(systemName: model.snapshotsPaused ? "pause.fill" : "clock")
                        .font(.system(size: 11, weight: .semibold))
                    SingleLineText(store.error ?? (model.snapshotsPaused ? "已暂停" : "每 5 秒更新"))
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button { Task { await store.sample() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                    }.disabled(store.loading).help("立即拍摄快照").accessibilityLabel("立即拍摄快照")
                }
                .foregroundStyle(Color.subtle)
                HStack(spacing: 8) {
                    Button {
                        if store.baseline == nil && !model.snapshotsPaused {
                            Task { await store.sample() }
                        } else {
                            model.snapshotsPaused.toggle()
                        }
                    } label: {
                        Text(store.baseline == nil ? "开始" : model.snapshotsPaused ? "继续" : "暂停")
                            .frame(maxWidth: .infinity).frame(height: 35)
                            .foregroundStyle(Color.white)
                            .background(Color.onSurface, in: .rect(cornerRadius: 11))
                    }
                    Button { confirmReset = true } label: {
                        Text("重设起点").frame(maxWidth: .infinity).frame(height: 35)
                            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                    }.disabled(before == nil || store.loading)
                }
                .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if let start = before?.date, let end = after?.date, model.canReview(from: start, to: end) {
                    Button {
                        model.review(from: start, to: end, title: "进程快照")
                    } label: {
                        Label("回看同期负载", systemImage: "gobackward")
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 32)
                    }
                    .help("查看对比期间已有的整机采样，最多 15 分钟")
                } else {
                    Text("切到别的页面也会保留起点。")
                        .font(.system(size: 12)).foregroundStyle(Color.subtle).frame(height: 32)
                }
            }
            .padding(.horizontal, 3)
        }
    }

    private func endpoint(_ name: String, _ frame: ProcessSnapshots.Frame?) -> some View {
        HStack(spacing: 6) {
            Text(name)
            if let date = frame?.date {
                Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                    .foregroundStyle(Color.onSurface.opacity(0.72))
            }
            Spacer(minLength: 0)
            Text(RAMSize.text(frame?.usedBytes)).fontWeight(.semibold)
        }
        .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.85)
        .monospacedDigit().frame(height: 29)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                TextField("进程名或 PID", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                    }.accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 12).frame(width: 171, height: 32)
                .background(Color.canvasBase, in: .rect(cornerRadius: 10))
            Spacer(minLength: 0)
            lifecycle("新启动", .started)
            lifecycle("已退出", .ended)
            Menu {
                ForEach(Order.allCases) { item in
                    Button {
                        sort = item
                    } label: {
                        if sort == item { Label(item.rawValue, systemImage: "checkmark") }
                        else { Text(item.rawValue) }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(sort.rawValue).fontWeight(.semibold)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .frame(width: 108, height: 32).background(Color.canvasBase, in: .rect(cornerRadius: 10))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("排序与筛选")
        }
    }

    private func lifecycle(_ label: String, _ filter: Order) -> some View {
        let n = store.changes.lazy.filter { $0.kind == (filter == .started ? .started : .ended) }.count
        return Button {
            sort = sort == filter ? .change : filter
        } label: {
            HStack(spacing: 5) {
                Text(label)
                Text(String(n)).font(.value(13))
            }
            .font(.system(size: 12, weight: .medium)).fixedSize()
            .foregroundStyle(sort == filter ? Color.onSurface : Color.subtle)
            .padding(.horizontal, 6).frame(height: 30)
            .background(sort == filter ? Color.sunny : .clear, in: .rect(cornerRadius: 10))
        }.accessibilityAddTraits(sort == filter ? .isSelected : [])
    }

    private var columns: some View {
        HStack(spacing: 6) {
            Text("当前用户进程").frame(maxWidth: .infinity, alignment: .leading)
            Text("起点").frame(width: 90, alignment: .trailing)
            Text(model.snapshotsPaused ? "快照" : "当前").frame(width: 90, alignment: .trailing)
            Text("内存变化").frame(width: 105, alignment: .trailing)
            Text("期间写入").frame(width: 88, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
        .padding(.horizontal, 10).frame(height: 34)
    }

    private var table: some View {
        let rows = sort.filter(store.changes, query: query)
        let scale = rows.lazy.compactMap { $0.delta?.magnitude }.max() ?? 0
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(rows) { change in
                        SnapshotLine(row: change, maxDelta: scale)
                    }
                } header: {
                    columns.background(Color.cardBase)
                        .overlay(alignment: .bottom) { Color.separatorLine.frame(height: 1) }
                }
            }
        }
        .id(sort)
        .overlay {
            if rows.isEmpty {
                SingleLineText(empty, alignment: .center).foregroundStyle(Color.subtle)
            }
        }
    }

    private var empty: String {
        if let error = store.error { return error }
        if store.loading { return "正在采样" }
        if store.baseline == nil { return "点「开始」拍摄第一张快照" }
        if !query.isEmpty { return "没有匹配的进程" }
        return "两次快照之间没有符合条件的进程"
    }

    static func difference(_ a: UInt64?, _ b: UInt64?) -> Int64? {
        guard let a, let b else { return nil }
        return Int64(exactly: max(a, b) - min(a, b)).map { a > b ? -$0 : $0 }
    }

    static func signed(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return (value > 0 ? "+" : value < 0 ? "−" : "") + RAMSize.text(value.magnitude)
    }
}

private struct SnapshotLine: View {
    let row: ProcessSnapshots.Change
    let maxDelta: UInt64

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                SingleLineText(row.name).font(.system(size: 13, weight: .semibold))
                Text("PID " + String(row.id.pid)).font(.system(size: 11)).foregroundStyle(Color.subtle)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(RAMSize.text(row.before)).foregroundStyle(Color.subtle).frame(width: 90, alignment: .trailing)
            Text(RAMSize.text(row.after)).frame(width: 90, alignment: .trailing)
            Text(delta).fontWeight(.semibold).padding(.trailing, 5).frame(width: 105, height: 25, alignment: .trailing)
                .background(alignment: .trailing) {
                    if let amount = row.delta, amount != 0 {
                        let fraction = Double(amount.magnitude) / Double(max(1, maxDelta))
                        RoundedRectangle(cornerRadius: 6)
                            .fill(amount > 0 ? Color.sunny.opacity(0.67) : Color.onSurface.opacity(0.11))
                            .frame(width: max(3, 105 * fraction))
                    }
                }
            Text(RAMSize.text(row.writtenBytes)).frame(width: 88, alignment: .trailing)
        }
        .lineLimit(1).minimumScaleFactor(0.84).font(.system(size: 12.5)).monospacedDigit()
        .padding(.horizontal, 10).frame(height: 42.5)
        .overlay(alignment: .bottom) { Color.separatorLine.frame(height: 0.5) }
        .help(row.name + "  ·  PID " + String(row.id.pid) + "  ·  " + delta)
    }

    private var delta: String {
        switch row.kind {
        case .existing: ProcessSnapshotPanel.signed(row.delta)
        case .started: "新启动"
        case .ended: "已退出"
        }
    }
}
