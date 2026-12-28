import AppKit
import SwiftUI

struct LocalPortsPanel: View {
    let model: Monitor
    private let preview: LocalPorts.Result?
    @State private var snapshot: LocalPorts.Result?
    @State private var query = ""
    @AppStorage("tools.ports.map") private var mapMode = true
    @State private var reload = 0
    @State private var loading = false
    @State private var failure: LocalPorts.Failure?
    @State private var updated: Date?
    @State private var stale = false
    @State private var receipt: Receipt?

    init(model: Monitor, preview: LocalPorts.Result? = nil) {
        self.model = model
        self.preview = preview
        _snapshot = State(initialValue: preview)
    }

    private struct Receipt {
        let id = UUID()
        let row: LocalPort
        let address: Bool
        let success: Bool
    }

    var body: some View {
        let rows = LocalPort.filtered(snapshot?.rows ?? [], by: query)
        VStack(spacing: 0) {
            controls(rows)
            Spacer().frame(height: 10)
            if rows.isEmpty {
                empty
            } else if mapMode {
                PortAtlas(rows: rows, canWatch: model.runWatch.active == nil,
                          feedback: receipt?.row, addressCopied: receipt?.address, success: receipt?.success,
                          copy: copy, route: route)
                    .disabled(loading)
            } else {
                table(rows)
            }
        }
        .frame(width: 816, height: 335)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress())
        .task(id: reload) {
            guard preview == nil else { return }
            loading = true
            failure = nil
            stale = false
            receipt = nil
            do {
                let result = try await LocalPorts.load()
                guard !Task.isCancelled else { return }
                snapshot = result
                updated = Date()
            } catch {
                guard !Task.isCancelled else { return }
                snapshot = nil
                updated = nil
                failure = error as? LocalPorts.Failure ?? .unavailable
            }
            loading = false
        }
        .task(id: receipt?.id) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            receipt = nil
        }
    }

    private func controls(_ rows: [LocalPort]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                TextField("端口、进程名或本机地址", text: $query)
                    .textFieldStyle(.plain)
                    .help("支持 PID、:3000 和 localhost:3000")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                    }.accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 12).frame(width: 212, height: 34)
            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
            if snapshot != nil {
                Text("\(Set(rows.map(\.port)).count) 个端口")
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Color.sunny, in: .rect(cornerRadius: 9))
                Text("\(Set(rows.map(\.pid)).count) 个进程").foregroundStyle(Color.subtle)
            }
            Spacer(minLength: 0)
            if loading {
                ProgressView().controlSize(.small)
            } else if stale {
                Text("进程已变化，请刷新")
            } else if let warning = snapshot?.warning {
                Label(warning.rawValue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.subtle)
            } else if let updated {
                HStack(spacing: 6) {
                    Text("更新于")
                    Text(updated, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                        .monospacedDigit()
                }.foregroundStyle(Color.subtle)
            } else {
                Text("当前用户 · TCP").foregroundStyle(Color.subtle)
            }
            HStack(spacing: 2) {
                ForEach([true, false], id: \.self) { map in
                    Button {
                        withAnimation(model.reduce ? nil : .smooth(duration: 0.19)) { mapMode = map }
                    } label: {
                        Image(systemName: map ? "square.grid.2x2.fill" : "list.bullet")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 28)
                            .background(mapMode == map ? .white : .clear, in: .rect(cornerRadius: 8))
                    }.help(map ? "端口地图" : "列表")
                        .accessibilityLabel(map ? "按端口归组" : "端口列表")
                        .accessibilityAddTraits(mapMode == map ? .isSelected : [])
                }
            }.padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 11))
            Button { reload += 1 } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 13).frame(height: 34)
                    .background(Color.onSurface, in: .rect(cornerRadius: 11)).foregroundStyle(.white)
            }.disabled(loading)
        }
        .font(.system(size: 12.5, weight: .medium)).frame(height: 36)
    }

    private var empty: some View {
        let error = failure != nil, searching = !query.isEmpty && snapshot?.rows.isEmpty == false
        return VStack(spacing: 11) {
            Image(systemName: error ? "exclamationmark" : searching ? "magnifyingglass" : "point.3.connected.trianglepath.dotted")
                .font(.system(size: 24, weight: .semibold))
                .frame(width: 54, height: 54).background(Color.sunny, in: .rect(cornerRadius: 17))
                .rotationEffect(.degrees(-6)).padding(.bottom, 5)
            Text(loading ? "正在读取端口" : failure?.rawValue ?? (searching ? "没有匹配的端口" : "当前用户没有监听中的 TCP 端口"))
                .font(.system(size: 17, weight: .semibold))
            if !loading {
                if searching {
                    Button("清空搜索") { query = "" }.fontWeight(.medium)
                } else {
                    Text(error ? "仅查询当前用户的进程，点「刷新」重新读取。" : "启动开发服务后，点右上角的「刷新」。")
                        .foregroundStyle(Color.subtle)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func table(_ rows: [LocalPort]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(rows) { row in line(row) }
                } header: {
                    HStack(spacing: 12) {
                        Text("端口").frame(width: 68, alignment: .leading)
                        Text("进程").frame(maxWidth: .infinity, alignment: .leading)
                        Text("PID").frame(width: 89, alignment: .leading)
                        Text("监听地址").frame(width: 170, alignment: .leading)
                        Text("操作").frame(width: 220, alignment: .leading)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                    .padding(.trailing, 7).padding(.horizontal, 10).frame(height: 31).background(Color.cardBase)
                    .overlay(alignment: .bottom) { Color.separatorLine.frame(height: 1) }
                }
            }
        }.id(query)
    }

    private func line(_ row: LocalPort) -> some View {
        let status = receipt?.row == row ? receipt : nil
        return HStack(spacing: 12) {
            Text(String(row.port)).font(.value(16)).monospacedDigit()
                .frame(width: 68, alignment: .leading)
            SingleLineText(row.name).font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(row.name)
            Button { copy(String(row.pid), row: row, address: false) } label: {
                HStack(spacing: 6) {
                    Text(String(row.pid)).monospacedDigit()
                    Image(systemName: status?.address == false ? (status?.success == true ? "checkmark" : "exclamationmark") : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.subtle)
                }.frame(width: 89, height: 30, alignment: .leading)
            }.accessibilityLabel("复制 PID \(row.pid)").help("复制 PID")
            HStack(spacing: 8) {
                Text(row.family.rawValue).font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 40, height: 21).background(Color.canvasBase, in: .rect(cornerRadius: 7))
                SingleLineText(row.host).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                    .help(row.host == "*" ? "此协议族的全部本机地址" : row.host)
            }.frame(width: 170, alignment: .leading)
            HStack(spacing: 8) {
                Button { copy(row.address, row: row, address: true) } label: {
                    Text(status?.address == true ? (status?.success == true ? "已复制" : "复制失败") : "复制地址")
                        .frame(width: 70, height: 28)
                        .background(status?.address == true ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 9))
                }.help("复制 " + row.address)
                Button { route(row, wait: false) } label: {
                    Text("定位").frame(width: 53, height: 28)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 9))
                }.disabled(loading).help("在任务管理中定位 " + row.name)
                Button { route(row, wait: true) } label: {
                    Text("等它跑完").frame(width: 74, height: 28)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 9))
                }.disabled(loading || model.runWatch.active != nil)
                    .help(model.runWatch.active == nil ? "选择 " + row.name : "正在等待其他进程")
            }.font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 10).frame(height: 43)
        .overlay(alignment: .bottom) { Color.separatorLine.frame(height: 0.5) }
    }

    private func route(_ row: LocalPort, wait: Bool) {
        guard let captured = snapshot?.owners[row.pid],
              let current = WatchedProcess.current(pid: row.pid), current.id == captured.id else {
            stale = true
            return
        }
        if wait { model.openRun(process: current) }
        else { model.locate(current) }
    }

    private func copy(_ text: String, row: LocalPort, address: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let success = pasteboard.setString(text, forType: .string)
        receipt = Receipt(row: row, address: address, success: success)
    }
}
