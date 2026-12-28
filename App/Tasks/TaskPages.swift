import AppKit
import SwiftUI

// The dashboard stays alive when its window closes. Pause the task reader when
// miniaturized, covered, or ordered out as well as when switching to another page.
private struct TaskRefresh: Equatable {
    let request: UUID
    let visible: Bool
}

private struct TaskVisibility: NSViewRepresentable {
    @Binding var visible: Bool
    final class Probe: NSView {
        var update: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let nc = NotificationCenter.default
            nc.removeObserver(self)
            if let window {
                nc.addObserver(
                    self, selector: #selector(changed),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            changed()
        }
        @objc func changed() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.update?(self.window?.occlusionState.contains(.visible) == true)
            }
        }
    }
    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.update = { visible = $0 }
        return view
    }
    func updateNSView(_ view: Probe, context: Context) {}
}

private struct TaskRule: View {
    var body: some View {
        Rectangle().fill(Color.separatorLine).frame(height: 1).allowsHitTesting(false)
    }
}

private struct TaskCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            .background(Color.cardBase, in: RoundedRectangle(cornerRadius: 22))
            .foregroundStyle(Color.onSurface).tint(Color.onSurface)
            .environment(\.colorScheme, .light)
    }
}

private struct ToolMark: View {
    enum Kind { case search, reload, clear, checked, sort, folder, job }
    let kind: Kind
    var size: CGFloat = 16
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 20, y: size.height / 20)
            var path = Path()
            func line(_ from: CGPoint, _ to: CGPoint) {
                path.move(to: from)
                path.addLine(to: to)
            }
            switch kind {
            case .search:
                path.addEllipse(in: CGRect(x: 2, y: 2, width: 12, height: 12))
                line(CGPoint(x: 12.5, y: 12.5), CGPoint(x: 18, y: 18))
            case .reload:
                path.addArc(
                    center: CGPoint(x: 10, y: 10), radius: 7.25,
                    startAngle: .degrees(6), endAngle: .degrees(329), clockwise: false)
                line(CGPoint(x: 12.5, y: 6.5), CGPoint(x: 16.5, y: 6.5))
                path.addLine(to: CGPoint(x: 16.5, y: 2.5))
            case .clear:
                line(CGPoint(x: 5, y: 5), CGPoint(x: 15, y: 15))
                line(CGPoint(x: 5, y: 15), CGPoint(x: 15, y: 5))
            case .checked:
                line(CGPoint(x: 4, y: 10.5), CGPoint(x: 8, y: 14))
                path.addLine(to: CGPoint(x: 16, y: 6))
            case .sort:
                line(CGPoint(x: 4, y: 7), CGPoint(x: 10, y: 13))
                path.addLine(to: CGPoint(x: 16, y: 7))
            case .folder:
                path.move(to: CGPoint(x: 2, y: 6))
                path.addLine(to: CGPoint(x: 2, y: 4))
                path.addLine(to: CGPoint(x: 8, y: 4))
                path.addLine(to: CGPoint(x: 10, y: 6))
                path.addLine(to: CGPoint(x: 18, y: 6))
                path.addLine(to: CGPoint(x: 18, y: 16))
                path.addLine(to: CGPoint(x: 2, y: 16))
                path.closeSubpath()
            case .job:
                line(CGPoint(x: 6, y: 5), CGPoint(x: 1, y: 10))
                path.addLine(to: CGPoint(x: 6, y: 15))
                line(CGPoint(x: 14, y: 5), CGPoint(x: 19, y: 10))
                path.addLine(to: CGPoint(x: 14, y: 15))
                line(CGPoint(x: 11.5, y: 4), CGPoint(x: 8.5, y: 16))
            }
            context.stroke(
                path, with: .foreground,
                style: .init(lineWidth: kind == .checked ? 2.5 : 1.8, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct TaskLink: ButtonStyle {
    var emphasized = false
    func makeBody(configuration: Configuration) -> some View {
        LinkBody(label: configuration.label, pressed: configuration.isPressed, emphasized: emphasized)
    }
    private struct LinkBody: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let emphasized: Bool
        @State private var hover = false
        var body: some View {
            label.font(.system(size: 12.5, weight: .semibold))
                .fixedSize()
                .foregroundStyle(emphasized ? Color.cardBase : Color.onSurface)
                .frame(minHeight: emphasized ? 34 : 28)
                .padding(.horizontal, emphasized ? 16 : 9)
                .background(
                    emphasized
                        ? Color.onSurface.opacity(hover ? 0.84 : 1)
                        : (hover ? Color.separatorLine : Color.canvasBase),
                    in: RoundedRectangle(cornerRadius: 9)
                )
                .opacity(pressed ? 0.62 : 1)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
    }
}

private struct InlineFilter: ToggleStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(configuration.isOn ? Color.sunny : Color.cardBase)
                    .frame(width: 15, height: 15)
                    .overlay {
                        if configuration.isOn {
                            ToolMark(kind: .checked, size: 13)
                        } else {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(Color.subtle.opacity(hover ? 1 : 0.5))
                        }
                    }
                configuration.label.font(.system(size: 12, weight: .medium)).fixedSize()
                    .foregroundStyle(configuration.isOn || hover ? Color.onSurface : Color.subtle)
            }
            .frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(SoftPress()).onHover { hover = $0 }
    }
}

private struct TaskControls: View {
    var options: [String]
    @Binding var selected: Int
    @Binding var search: String
    var prompt: String
    var filterTitle: String = ""
    var filterHelp: String = ""
    var filter: Binding<Bool>? = nil
    var tree: Binding<Bool>? = nil
    var reload: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var slider
    @FocusState private var searching: Bool
    @State private var hovered: Int?
    @State private var refreshes = 0
    @State private var overRefresh = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(options.indices, id: \.self) { idx in
                    Button {
                        withAnimation(reduce ? nil : .snappy(duration: 0.22)) { selected = idx }
                    } label: {
                        Text(options[idx]).font(.system(size: 13, weight: .semibold))
                            .monospacedDigit().fixedSize()
                            .foregroundStyle(selected == idx || hovered == idx ? Color.onSurface : Color.subtle)
                            .padding(.horizontal, 14).frame(height: 33)
                            .background {
                                if selected == idx {
                                    RoundedRectangle(cornerRadius: 10).fill(Color.sunny)
                                        .matchedGeometryEffect(id: "selection", in: slider)
                                } else if hovered == idx {
                                    RoundedRectangle(cornerRadius: 10).fill(Color.canvasBase)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .onHover { over in hovered = over ? idx : nil }
                    .accessibilityAddTraits(selected == idx ? .isSelected : [])
                }
            }
            if let tree { TaskViewMode(grouped: tree) }
            Spacer(minLength: 0)
            if let filter {
                Toggle(filterTitle, isOn: filter).toggleStyle(InlineFilter()).padding(.trailing, 9)
                    .help(filterHelp.isEmpty ? filterTitle : filterHelp)
            }
            HStack(spacing: 8) {
                ToolMark(kind: .search, size: 15).foregroundStyle(searching ? Color.onSurface : Color.subtle)
                TextField(prompt, text: $search, prompt: Text(prompt).foregroundColor(.subtle))
                    .textFieldStyle(.plain).focused($searching)
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        ToolMark(kind: .clear, size: 15).frame(height: 20)
                    }
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 12).frame(width: 217, height: 33)
            .background(Color.canvasBase, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(searching ? Color.onSurface.opacity(0.40) : .clear, lineWidth: 1)
                    .allowsHitTesting(false))
            Button {
                refreshes += 1
                reload()
            } label: {
                ToolMark(kind: .reload, size: 17)
                    .rotationEffect(.degrees(reduce ? 0 : 360 * Double(refreshes)))
                    .animation(.easeOut(duration: 0.36), value: refreshes)
                    .frame(width: 33, height: 33)
                    .background(
                        overRefresh ? Color.separatorLine : Color.canvasBase,
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .contentShape(Rectangle())
            }
            .onHover { overRefresh = $0 }.help("立即刷新").accessibilityLabel("立即刷新")
        }
        .buttonStyle(SoftPress()).font(.system(size: 12.5))
    }
}

private struct TaskLine: View {
    let title: String
    let content: String
    init(_ title: String, _ content: String) {
        self.title = title
        self.content = content
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).foregroundStyle(Color.subtle).fixedSize()
            Spacer(minLength: 0)
            SingleLineText(content, alignment: .trailing).textSelection(.enabled)
        }
        .font(.system(size: 12.5)).monospacedDigit().frame(minHeight: 18)
    }
}

private struct TaskEmpty: View {
    let symbol: ToolMark.Kind
    let message: String
    var body: some View {
        VStack(spacing: 13) {
            ToolMark(kind: symbol, size: 23).foregroundStyle(Color.onSurface)
                .frame(width: 48, height: 48)
                .background(Color.canvasBase, in: RoundedRectangle(cornerRadius: 14))
            SingleLineText(message, alignment: .center).font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(Color.subtle).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SideDetail<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 22).padding(.trailing, 4).padding(.vertical, 5)
        }
        .scrollBounceBehavior(.basedOnSize).frame(width: 277)
        .overlay(alignment: .leading) { Rectangle().fill(Color.separatorLine).frame(width: 1) }
    }
}

private struct TaskFigure: View {
    var title: String
    var value: String
    var unit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.value(27)).lineLimit(1).minimumScaleFactor(0.60).textSelection(.enabled)
                if !unit.isEmpty { Text(unit).font(.system(size: 12.5, weight: .medium)).fixedSize() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TaskFoot: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 11.5)).foregroundStyle(Color.subtle)
            .frame(height: 27).padding(.top, 8).overlay(alignment: .top) { TaskRule() }
    }
}

private struct ProcessDetail: View {
    let task: RunningTask
    let allowQuit: Bool
    var parent: RunningTask? = nil
    var jump: ((RunningID) -> Void)? = nil
    @State private var confirm = false
    @State private var lastRequest: Date?
    @State private var offerForceQuit = false
    @State private var confirmForceQuit = false
    @State private var response: String?
    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            ProcessMark(task: task, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                SingleLineText(task.name).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
                HStack(spacing: 5) {
                    Text(task.category.title).fontWeight(.medium).foregroundStyle(task.category.ink).fixedSize()
                    Text("·  PID \(String(task.id.pid))  ·").foregroundStyle(Color.subtle).fixedSize()
                    SingleLineText(task.owner).foregroundStyle(Color.subtle)
                }
                .font(.system(size: 11.5))
            }
        }
        let memory = task.ramText.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        HStack(spacing: 10) {
            TaskFigure(
                title: "CPU 占用率", value: task.cpuText.replacingOccurrences(of: "%", with: ""),
                unit: task.cpu == nil ? "" : "%")
            TaskFigure(
                title: "常驻内存", value: memory.first.map(String.init) ?? "—",
                unit: memory.count > 1 ? String(memory[1]) : "")
        }
        .padding(.vertical, 6)
        TaskRule()
        if let tool = task.tool {
            TaskLine("类型", tool.kind)
            if let project = tool.project { TaskLine("工程", project) }
            if let scheme = tool.scheme { TaskLine("方案", scheme) }
            if let module = tool.module { TaskLine("模块", module) }
        }
        TaskLine("线程", task.threads.map(String.init) ?? "—")
        if let parent, let jump {
            Button { jump(parent.id) } label: {
                HStack(spacing: 6) {
                    Text("父进程").foregroundStyle(Color.subtle).fixedSize()
                    Spacer(minLength: 0)
                    SingleLineText(parent.name, alignment: .trailing).allowsHitTesting(false)
                    Text("· \(String(parent.id.pid))").fixedSize()
                    ToolMark(kind: .sort, size: 11).rotationEffect(.degrees(-90))
                }
                .font(.system(size: 12.5)).monospacedDigit().frame(minHeight: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress()).help("定位到 \(parent.name)")
        } else {
            TaskLine("父进程 PID", String(task.parent))
        }
        TaskLine("启动时间", task.id.started.formatted(.dateTime.month().day().hour().minute().second()))
        if allowQuit {
            TaskRule()
            if task.canQuit {
                Button("请求退出应用") { confirm = true }
                    .buttonStyle(TaskLink(emphasized: true))
                    .alert("要退出“\(task.name)”吗？", isPresented: $confirm) {
                        Button("取消", role: .cancel) {}
                        Button("请求退出", role: .destructive) {
                            guard let application = task.verifyQuitTarget() else {
                                response = "应用已退出或身份有变化，未发送请求。"
                                return
                            }
                            response = application.terminate() ? "已发出退出请求，应用可能提示保存。" : "应用未接受退出请求。"
                            lastRequest = Date()
                        }
                    } message: {
                        Text("PID \(String(task.id.pid))。请先保存工作。将发送正常退出请求，应用可以拒绝。")
                    }
                    .task(id: lastRequest) {
                        offerForceQuit = false
                        guard lastRequest != nil else { return }
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        offerForceQuit = task.verifyQuitTarget() != nil
                    }
                if let response { Text(response).font(.caption).foregroundStyle(Color.subtle) }
                if offerForceQuit {
                    Button("强制退出") { confirmForceQuit = true }
                        .buttonStyle(TaskLink())
                        .alert("强制退出“\(task.name)”？", isPresented: $confirmForceQuit) {
                            Button("取消", role: .cancel) {}
                            Button("强制退出", role: .destructive) {
                                guard let application = task.verifyQuitTarget() else {
                                    response = "应用已退出或身份有变化，未发送请求。"
                                    return
                                }
                                response = application.forceTerminate() ? "已请求强制退出。" : "系统拒绝强制退出。"
                                offerForceQuit = false
                            }
                        } message: {
                            Text("PID \(String(task.id.pid))。强制退出可能丢失尚未保存的工作。若应用正在等待保存，请取消并回到该应用。")
                        }
                }
            } else {
                Text("仅可请求退出当前用户的普通应用。").font(.caption).foregroundStyle(Color.subtle)
            }
        }
    }
}

private struct TaskHighlight: ViewModifier {
    let selected: Bool
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .frame(height: 32)
            .padding(.horizontal, 11)
            .background(
                selected
                    ? Color.sunny.opacity(hovered ? 0.30 : 0.20) : Color.canvasBase.opacity(hovered ? 0.88 : 0),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TaskViewMode: View {
    @Binding var grouped: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var slider

    private func option(_ value: Bool, _ title: String) -> some View {
        Button {
            withAnimation(reduce ? nil : .snappy(duration: 0.23)) { grouped = value }
        } label: {
            HStack(spacing: 5) {
                Canvas { context, _ in
                    var path = Path()
                    for i in 0...2 {
                        let y = CGFloat(i * 5 + 2)
                        path.move(to: CGPoint(x: value && i > 0 ? 7 : 1, y: y))
                        path.addLine(to: CGPoint(x: 13, y: y))
                    }
                    if value {
                        path.move(to: CGPoint(x: 2, y: 5))
                        path.addLine(to: CGPoint(x: 2, y: 11))
                        path.addLine(to: CGPoint(x: 4, y: 11))
                    }
                    context.stroke(
                        path, with: .foreground,
                        style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 14, height: 14).accessibilityHidden(true)
                Text(title)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(grouped == value ? Color.onSurface : .subtle)
            .frame(width: 59, height: 27)
            .background {
                if grouped == value {
                    RoundedRectangle(cornerRadius: 8).fill(Color.cardBase)
                        .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "mode", in: slider)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(grouped == value ? .isSelected : [])
        .help(value ? "按父子关系分组，点击箭头展开子进程" : "按当前排序平铺进程")
    }

    var body: some View {
        HStack(spacing: 2) {
            option(false, "平铺")
            option(true, "分组")
        }
        .padding(3).background(Color.canvasBase, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct TaskTableLayout: Equatable {
    let wide: Bool
    let dense: Bool
    let width: CGFloat

    var columns: [TaskColumn] { wide ? TaskColumn.extended : TaskColumn.standard }
    var height: CGFloat { dense ? 26 : wide ? 36 : 33 }
    var parentName: Bool { wide && width >= 770 }
    var step: CGFloat { width < 630 ? 13 : 17 }
    var tight: Bool { wide && width < 650 }

    func columnWidth(_ column: TaskColumn) -> CGFloat? {
        switch column {
        case .metric(.name): nil
        case .metric(.pid): tight ? 43 : 49
        case .metric(.cpu): tight ? 59 : 68
        case .metric(.memory): tight ? 70 : 82
        case .threads: tight ? 42 : 48
        case .parent: parentName ? min(194, width * 0.20) : (tight ? 53 : 62)
        case .owner: width >= 700 ? 85 : (tight ? 54 : 70)
        }
    }
}

// Keep action closures outside the equality boundary. Repeated samples can reorder rows without
// reloading their icons. Numeric changes do not invalidate the name, badge or category legend.
private struct TaskProcessName: View, Equatable {
    let row: TaskOutline.Row
    let selected: Bool
    let size: CGFloat

    nonisolated static func == (a: Self, b: Self) -> Bool {
        let x = a.row
        let y = b.row
        return x.id == y.id && x.task.name == y.task.name && x.task.uid == y.task.uid
            && (x.task.app != nil) == (y.task.app != nil) && (x.task.tool != nil) == (y.task.tool != nil)
            && x.children == y.children && x.open == y.open && x.context == y.context
            && a.size == b.size && a.selected == b.selected
    }

    var body: some View {
        let category = row.task.category
        HStack(spacing: 5) {
            ProcessMark(task: row.task, size: size)
            SingleLineText(row.task.name)
                .accessibilityLabel("\(row.task.name)，\(category.title)")
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(row.context ? Color.subtle : .onSurface)
                .allowsHitTesting(false)
            if row.children > 0 {
                Text(String(row.children)).font(.system(size: 10, weight: .semibold))
                    .monospacedDigit().fixedSize().padding(.horizontal, 5).frame(height: 16)
                    .background(row.open ? Color.sunny.opacity(0.68) : Color.canvasBase, in: Capsule())
                    .help("直接子进程数")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help("\(row.task.name) · \(category.title)" + (row.context ? " · 匹配项的上级进程" : ""))
    }
}

private struct TaskProcessData: View, Equatable {
    let name: TaskProcessName
    let parentName: String?
    let layout: TaskTableLayout

    nonisolated static func == (a: Self, b: Self) -> Bool {
        let x = a.name.row.task
        let y = b.name.row.task
        return a.layout == b.layout && a.name == b.name && x.cpu == y.cpu && x.resident == y.resident
            && (!a.layout.wide || (x.threads == y.threads && x.parent == y.parent && a.parentName == b.parentName))
    }

    var body: some View {
        let task = name.row.task
        return HStack(spacing: 5) {
            name.equatable()
            Text(String(task.id.pid)).foregroundStyle(Color.subtle)
                .frame(width: layout.columnWidth(.metric(.pid)), alignment: .trailing)
            Text(task.cpuText).fontWeight((task.cpu ?? 0) >= 90 ? .bold : .regular).minimumScaleFactor(0.82)
                .frame(width: layout.columnWidth(.metric(.cpu)), alignment: .trailing)
            Text(task.ramText).minimumScaleFactor(0.86)
                .frame(width: layout.columnWidth(.metric(.memory)), alignment: .trailing)
            if layout.wide {
                Text(task.threads.map(String.init) ?? "—")
                    .frame(width: layout.columnWidth(.threads), alignment: .trailing)
                let label = parentName.map { "\($0) · \(task.parent)" } ?? String(task.parent)
                HStack(spacing: 4) {
                    if layout.parentName, let parentName {
                        SingleLineText(parentName, alignment: .trailing).allowsHitTesting(false)
                        Text("·")
                    }
                    Text(String(task.parent)).fixedSize()
                }
                .foregroundStyle(Color.subtle)
                .frame(width: layout.columnWidth(.parent), alignment: .trailing)
                .contentShape(Rectangle()).help(label)
                HStack(spacing: 0) {
                    SingleLineText(task.owner, alignment: .trailing)
                        .foregroundStyle(Color.subtle).allowsHitTesting(false)
                }
                .frame(width: layout.columnWidth(.owner), alignment: .trailing)
                .contentShape(Rectangle()).help(task.owner)
            }
        }
        .frame(height: layout.height).contentShape(Rectangle())
        .font(.system(size: layout.dense ? 12 : 12.5)).monospacedDigit().lineLimit(1)
    }
}

private struct TaskProcessRow: View {
    let row: TaskOutline.Row
    let parentName: String?
    let layout: TaskTableLayout
    let grouped: Bool
    let selected: Bool
    let select: () -> Void
    let toggle: () -> Void
    @State private var hovered = false
    @State private var overArrow = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var indent: CGFloat {
        // Leave room for the process icon, name and child count on deeply nested rows.
        let metrics = layout.columns.reduce(CGFloat.zero) { width, column in
            guard let columnWidth = layout.columnWidth(column) else { return width }
            return width + columnWidth + 5
        }
        let available = layout.width - metrics - 20 - 23 - 150
        let depth = min(row.depth, layout.width > 700 ? 8 : 4)
        return min(CGFloat(depth) * layout.step, max(layout.step, available))
    }

    private var branch: some View {
        HStack(spacing: 0) {
            if row.depth > 0 {
                Path { path in
                    let end = layout.step + (row.children > 0 ? 3 : 17)
                    path.move(to: CGPoint(x: 11.5, y: 0))
                    path.addLine(to: CGPoint(x: 11.5, y: layout.height / 2 - 4))
                    path.addQuadCurve(
                        to: CGPoint(x: 15.5, y: layout.height / 2),
                        control: CGPoint(x: 11.5, y: layout.height / 2))
                    path.addLine(to: CGPoint(x: end, y: layout.height / 2))
                }
                .stroke(Color.subtle.opacity(0.35), lineWidth: 1)
                .frame(width: layout.step, height: layout.height)
                .padding(.leading, max(0, indent - layout.step))
                .accessibilityHidden(true)
            }
            if row.children > 0 {
                Button(action: toggle) {
                    ToolMark(kind: .sort, size: 14)
                        .rotationEffect(.degrees(row.open ? 0 : -90))
                        .foregroundStyle(row.open || overArrow ? Color.onSurface : .subtle)
                        .frame(width: 19, height: 19)
                        .background(overArrow ? Color.sunny : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .frame(width: 23, height: layout.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress()).onHover { overArrow = $0 }
                .accessibilityLabel("\(row.open ? "收起" : "展开") \(row.task.name) 的 \(row.children) 个子进程")
                .help("\(row.open ? "收起" : "展开") \(row.children) 个子进程")
            } else {
                Color.clear.frame(width: 23, height: layout.height)
                    .contentShape(Rectangle()).onTapGesture(perform: select).accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if grouped { branch }
            Button(action: select) {
                TaskProcessData(
                    name: TaskProcessName(row: row, selected: selected, size: layout.dense || layout.tight ? 17 : 20),
                    parentName: parentName, layout: layout
                ).equatable()
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    selected
                        ? Color.sunny.opacity(hovered ? 0.30 : 0.20) : Color.canvasBase.opacity(hovered ? 0.85 : 0)
                )
                .overlay(alignment: .leading) {
                    if selected {
                        Capsule().fill(Color.sunny).frame(width: 3.5, height: layout.height * 0.52)
                            .padding(.leading, 1)
                    }
                }
                .animation(reduce ? nil : .easeOut(duration: 0.11), value: hovered)
        }
        .onHover { hovered = $0 }
    }
}

private struct DirectChildren: View {
    let children: [RunningTask]
    let jump: (RunningID) -> Void

    var body: some View {
        if !children.isEmpty {
            TaskRule()
            HStack {
                Text("直接子进程 · \(children.count)").fontWeight(.semibold)
                Spacer()
                Text(children.count > 5 ? "CPU 前 5 项" : "CPU").foregroundStyle(Color.subtle)
            }
            .font(.system(size: 12))
            VStack(spacing: 2) {
                ForEach(children.prefix(5)) { child in
                    Button {
                        jump(child.id)
                    } label: {
                        HStack(spacing: 6) {
                            ProcessMark(task: child, size: 16)
                            SingleLineText(child.name).allowsHitTesting(false)
                                .accessibilityLabel("\(child.name)，\(child.category.title)")
                            Spacer(minLength: 0)
                            let maxCPU = max(100, children.first?.cpu ?? 0)
                            let fraction = min(1, max(0, (child.cpu ?? 0) / maxCPU))
                            Capsule().fill(Color.canvasBase).frame(width: 34, height: 5)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.sunny).frame(width: 34 * fraction)
                                }
                                .accessibilityHidden(true)
                            Text(child.cpuText).frame(width: 56, alignment: .trailing).minimumScaleFactor(0.8)
                        }
                        .lineLimit(1).monospacedDigit().font(.system(size: 12))
                        .padding(.horizontal, 6).frame(height: 27).contentShape(Rectangle())
                    }
                    .buttonStyle(QuietButton())
                    .help("定位到 \(child.name) · PID \(String(child.id.pid))")
                }
            }
        }
    }
}

struct TasksPage: View {
    let center: TaskCenter
    var wide: Bool
    var treeInitially: Bool
    var dense: Bool
    var expand: () -> Void
    let waitFor: ((RunningTask) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var visible = false
    @State private var refresh = UUID()
    @State private var lastRequestID: UUID?
    @State private var query = ""
    @State private var scope = 0
    @State private var sort = TaskColumn.metric(.cpu)
    @State private var ascending = false
    @State private var activeOnly = false
    @State private var selected: RunningID?
    @State private var grouped: Bool
    @State private var disclosure = TaskDisclosure()
    @State private var searchDisclosure = TaskDisclosure(.expanded)
    @State private var showDetails = true
    @State private var destination: RunningID?

    init(
        center: TaskCenter, wide: Bool = false, treeInitially: Bool = false, dense: Bool = false,
        expand: @escaping () -> Void = {}, initialTarget: RunningID? = nil, waitFor: ((RunningTask) -> Void)? = nil
    ) {
        self.waitFor = waitFor
        self.center = center
        self.wide = wide
        self.treeInitially = treeInitially
        self.dense = dense
        self.expand = expand
        _grouped = State(initialValue: initialTarget == nil && treeInitially)
        if let initialTarget {
            _query = State(initialValue: String(initialTarget.pid))
            _selected = State(initialValue: initialTarget)
        }
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var motion: Animation? { reduce ? nil : .snappy(duration: 0.24, extraBounce: 0.035) }

    private var outline: TaskOutline {
        let source = center.rows.filter { task in
            let included = scope == 0 || (scope == 1 && task.uid == getuid()) || (scope == 2 && task.app != nil)
            return included && (!activeOnly || (task.cpu ?? 0) >= 0.05)
        }
        return TaskOutline(
            source, grouped: grouped, query: query,
            disclosure: searching ? searchDisclosure : disclosure,
            column: sort, ascending: ascending)
    }

    private func setDisclosure(_ value: TaskDisclosure) {
        withAnimation(motion) {
            if searching { searchDisclosure = value } else { disclosure = value }
        }
    }

    private func toggle(_ id: RunningID) {
        var next = searching ? searchDisclosure : disclosure
        next.prune(Set(center.rows.map(\.id)))
        next.toggle(id)
        setDisclosure(next)
    }

    private func headings(_ layout: TaskTableLayout) -> some View {
        HStack(spacing: 5) {
            ForEach(layout.columns, id: \.self) { column in
                Button {
                    if sort == column {
                        ascending.toggle()
                    } else {
                        sort = column
                        ascending = column.startsAscending
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(column.title).minimumScaleFactor(0.85)
                        if sort == column {
                            ToolMark(kind: .sort, size: 12).rotationEffect(.degrees(ascending ? 180 : 0))
                        }
                    }
                    .foregroundStyle(sort == column ? Color.onSurface : Color.subtle)
                    .frame(width: layout.columnWidth(column), alignment: .trailing)
                    .frame(maxWidth: column == .metric(.name) ? .infinity : nil, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .help(grouped ? "按\(column.title)为同级进程排序" : "按\(column.title)排序")
            }
        }
        .lineLimit(1).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 30)
        .background(Color.canvasBase.opacity(0.70), in: RoundedRectangle(cornerRadius: 8))
    }

    private func table(_ list: TaskOutline, current: RunningID?, layout: TaskTableLayout) -> some View {
        VStack(spacing: 0) {
            if list.rows.isEmpty {
                headings(layout)
                TaskEmpty(symbol: .search, message: center.failed ? "进程读取失败，请重试" : center.snapshotDate == nil ? "正在读取进程" : "没有匹配的进程")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Section {
                                ForEach(list.rows) { row in
                                    TaskProcessRow(
                                        row: row,
                                        parentName: wide ? list.parent(of: row.task)?.name : nil,
                                        layout: layout, grouped: grouped, selected: current == row.id,
                                        select: { selected = row.id }, toggle: { toggle(row.id) }
                                    )
                                    .contextMenu {
                                        if let waitFor, row.task.uid == getuid(), row.id.pid != getpid() {
                                            Button("等它跑完", systemImage: "flag.checkered") { waitFor(row.task) }
                                        }
                                    }
                                    .transition(reduce ? .identity : .opacity.combined(with: .offset(y: -7)))
                                }
                            } header: {
                                headings(layout).background(Color.cardBase)
                            }
                        }
                    }
                    .id("\(scope)\(sort.title)\(ascending)\(query)\(activeOnly)")
                    .onChange(of: destination) {
                        guard let destination else { return }
                        withAnimation(motion) { proxy.scrollTo(destination, anchor: .center) }
                        self.destination = nil
                    }
                }
            }
        }
    }

    private func detail(_ current: RunningTask?, in list: TaskOutline) -> some View {
        let jump: (RunningID) -> Void = { id in
            guard list.pinned(id) != nil else { return }
            if grouped { setDisclosure(list.revealing(id, in: disclosure)) }
            selected = id
            destination = id
        }
        return SideDetail {
            if let current {
                ProcessDetail(
                    task: current, allowQuit: selected != nil,
                    parent: wide && !searching ? list.parent(of: current) : nil, jump: jump
                )
                .id(current.id)
                if selected == nil {
                    TaskRule()
                    Button("固定详情") { selected = current.id }
                        .buttonStyle(TaskLink(emphasized: true))
                }
                if wide && !searching {
                    DirectChildren(children: list.children(of: current.id), jump: jump)
                }
            } else if selected != nil {
                Text("固定的进程已结束或不在列表中。")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
                Button("取消固定") { selected = nil }.buttonStyle(TaskLink())
            } else {
                Text("选择进程查看详情").font(.system(size: 13, weight: .medium))
            }
        }
    }

    private func footer(_ list: TaskOutline) -> some View {
        HStack(spacing: 9) {
            Text(searching ? "匹配 \(list.matches) 项" : "\(list.matches) 个\(scope == 2 ? "应用" : "进程")")
                .monospacedDigit()
            if grouped && list.rows.contains(where: { $0.children > 0 }) {
                Button(list.allOpen ? "全部收起" : "全部展开") {
                    setDisclosure(TaskDisclosure(list.allOpen ? .collapsed : .expanded))
                }
                .buttonStyle(TaskLink())
            }
            Rectangle().fill(Color.separatorLine).frame(width: 1, height: 14).accessibilityHidden(true)
            ProcessLegend()
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Text("每个核心满载为 100%   ·   内存按常驻集计").fixedSize()
                Text("单核 100%   ·   常驻内存").fixedSize()
                Image(systemName: "info.circle").accessibilityLabel("每个核心满载为 100%，内存按常驻集计")
            }
            .help("每个核心满载为 100%，内存按常驻集计")
            if selected != nil {
                Button("取消固定") { selected = nil }.buttonStyle(TaskLink())
            }
            Button(showDetails ? "隐藏详情" : "显示详情") {
                withAnimation(motion) { showDetails.toggle() }
            }
            .buttonStyle(TaskLink())
        }
        .lineLimit(1).modifier(TaskFoot())
    }

    private func currentTask(in list: TaskOutline) -> RunningTask? {
        if let selected { return list.pinned(selected) }
        // The service manager is the common root of most processes, independent of CPU or memory order.
        if grouped && !searching, let row = list.rows.first(where: { $0.id.pid > 1 }) { return row.task }
        return list.rows.first(where: { !$0.context })?.task
    }

    var body: some View {
        let list = outline
        let current = currentTask(in: list)
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                TaskControls(
                    options: ["全部", "我的", "应用"], selected: $scope, search: $query,
                    prompt: "搜索进程名称或 PID", filterTitle: "仅活跃",
                    filterHelp: "仅显示最近一次 CPU 占用率达到 0.05% 的进程", filter: $activeOnly, tree: $grouped
                ) { refresh = UUID() }
                WorkspaceWindowButton(title: "任务管理", hint: "展开窗口，查看线程、父进程和用户", wide: wide, expand: expand)
            }
            HStack(alignment: .top, spacing: 16) {
                GeometryReader { area in
                    table(
                        list, current: current?.id, layout: .init(wide: wide, dense: dense, width: area.size.width))
                }
                if showDetails {
                    detail(current, in: list)
                        .transition(reduce ? .identity : .opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .clipped()
            footer(list)
        }
        .modifier(TaskCard())
        .onChange(of: treeInitially) { grouped = treeInitially }
        .onChange(of: activeOnly) { selected = nil }
        .onChange(of: scope) { selected = nil }
        .onChange(of: query) {
            selected = nil; searchDisclosure = TaskDisclosure(.expanded)
        }
        .background(TaskVisibility(visible: $visible).frame(width: 0, height: 0))
        .task(id: TaskRefresh(request: refresh, visible: visible)) {
            // Entering the page or pressing Refresh should fill the table even if
            // window occlusion has not settled. Losing visibility never starts a new scan.
            guard visible || lastRequestID != refresh else { return }
            lastRequestID = refresh
            await center.watch(xcode: false, continuous: visible)
        }
    }
}

private struct RecordDetail: View {
    let record: BuildRecord
    let compare: () -> Void
    let review: ((BuildRecord) -> Void)?
    let canReview: ((BuildRecord) -> Bool)?
    @State private var failure = false

    private func showLog(open: Bool) {
        let file = record.id
        guard ["xcactivitylog", "xcresult"].contains(file.pathExtension),
            file.resolvingSymlinksInPath().deletingLastPathComponent().path
                == file.deletingLastPathComponent().resolvingSymlinksInPath().path,
            FileManager.default.fileExists(atPath: file.path)
        else {
            failure = true
            return
        }
        if open {
            failure = !NSWorkspace.shared.open(file)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    var body: some View {
        SingleLineText(record.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
        HStack(spacing: 10) {
            TaskFigure(
                title: record.kind + "耗时",
                value: record.duration.map { String(format: "%.1f", $0) } ?? "—",
                unit: record.duration == nil ? "" : "秒")
            VStack(alignment: .leading, spacing: 7) {
                Text("结果").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
                Text(record.status).font(.system(size: 19, weight: .semibold))
                    .frame(height: 28)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        TaskRule()
        TaskLine("工程", record.project)
        TaskLine("任务", record.variant)
        TaskLine("开始", record.date.formatted(.dateTime.month().day().hour().minute().second()))
        TaskLine(
            "错误 / 警告", (record.errors.map(String.init) ?? "—") + " / " + (record.warnings.map(String.init) ?? "—"))
        if record.testing { TaskLine("测试失败", record.failures.map(String.init) ?? "—") }
        TaskRule()
        HStack(spacing: 10) {
            Button("构建对照", action: compare).buttonStyle(TaskLink())
            BuildReviewLink(record: record, review: review, canReview: canReview)
        }
        HStack(spacing: 7) {
            Button("打开记录") { showLog(open: true) }.buttonStyle(TaskLink()).fixedSize()
            Button("定位日志") { showLog(open: false) }.buttonStyle(TaskLink())
                .help("在访达中显示构建或测试日志")
            if let workspace = record.workspace {
                Button("工程目录") {
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory),
                          isDirectory.boolValue else { failure = true; return }
                    failure = false
                    NSWorkspace.shared.activateFileViewerSelecting([workspace])
                }
                .buttonStyle(TaskLink()).help("在访达中显示 " + (workspace.path as NSString).abbreviatingWithTildeInPath)
            }
        }
        if failure { Text("文件已移动或无法访问").font(.caption).foregroundStyle(Color.subtle) }
    }
}

private struct DeveloperHead: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            .padding(.horizontal, 10).frame(height: 30)
            .background(Color.canvasBase.opacity(0.70), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct XcodePage: View {
    let center: TaskCenter
    var review: ((BuildRecord) -> Void)? = nil
    var canReview: ((BuildRecord) -> Bool)? = nil
    @State private var visible = false
    @State private var refresh = UUID()
    @State private var lastRequestID: UUID?
    @State private var query = ""
    @State private var scope = 0
    @State private var selected: RunningID?
    @State private var recordID: URL?
    @State private var failedOnly = false

    private func findDocuments() {
        scope = 2
        query = ""
        failedOnly = false
        Task {
            await center.requestDocuments()
            if center.documentsAccess == .allowed { refresh = UUID() }
        }
    }

    private var documentAction: some View {
        Button(center.documentsAccess == .requesting ? "正在请求访问" : "查找文稿中的构建", action: findDocuments)
            .buttonStyle(TaskLink(emphasized: center.logs.isEmpty))
            .disabled(center.documentsAccess == .requesting)
            .fixedSize()
            .help("由 macOS 请求文稿文件夹的读取权限，只查找 Xcode 构建和测试记录")
    }

    @ViewBuilder private var emptyHistory: some View {
        if !center.logs.isEmpty {
            TaskEmpty(symbol: .search, message: "没有匹配的记录")
        } else if center.needsDocuments && (!center.loadingHistory || center.logNotice != nil) {
            VStack(spacing: 12) {
                ToolMark(kind: .folder, size: 25)
                    .foregroundStyle(Color.onSurface)
                    .frame(width: 50, height: 50)
                    .background(Color.sunny, in: .rect(cornerRadius: 15))
                Text(center.documentsAccess == .blocked ? "无法访问“文稿”" : "还没找到构建记录")
                    .font(.system(size: 17, weight: .semibold))
                Text(center.documentsAccess == .blocked
                     ? "请在「系统设置 → 隐私与安全性 → 文件与文件夹」里允许 Undula 访问文稿。"
                     : "如果工程放在“文稿”里，需要先允许 Undula 读取这个文件夹。")
                    .font(.system(size: 13)).foregroundStyle(Color.subtle)
                HStack(spacing: 12) {
                    documentAction
                    Button("选择构建目录", action: chooseFolder).buttonStyle(TaskLink())
                }.padding(.top, 6)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !center.usesCustomDirectory && center.documentsAccess == .allowed && !center.loadingHistory {
            // A successful folder open and an up-to-date Spotlight index are independent.
            VStack(spacing: 12) {
                Text("已允许访问“文稿”").font(.system(size: 17, weight: .semibold))
                SingleLineText(center.logNotice ?? "未找到构建记录", alignment: .center)
                    .font(.system(size: 13)).foregroundStyle(Color.subtle)
                Text("首次允许后，若记录还没出现，请按 ⌘Q 退出并重新打开 Undula。")
                    .font(.system(size: 13)).foregroundStyle(Color.subtle).fixedSize()
                HStack(spacing: 12) {
                    Button("重新查找") { refresh = UUID() }.buttonStyle(TaskLink(emphasized: true))
                    Button("选择构建目录", action: chooseFolder).buttonStyle(TaskLink())
                }.padding(.top, 6)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TaskEmpty(symbol: .folder, message: center.loadingHistory ? "正在读取记录" : center.logNotice ?? "未找到记录")
        }
    }

    private func changeDirectory(to url: URL?) {
        if let url { center.setDirectory(url, manual: true) }
        else { center.useAutomaticDirectory() }
        recordID = nil
        query = ""
        failedOnly = false
        refresh = UUID()
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        if center.logNotice == nil || !center.logs.isEmpty { picker.directoryURL = center.root }
        picker.message = "选择 DerivedData 或含 Logs 文件夹的单个工程构建目录"
        picker.prompt = "选择目录"
        if picker.runModal() == .OK, let url = picker.url {
            changeDirectory(to: url)
        }
    }

    private func jobs(_ list: [RunningTask]) -> some View {
        let current = list.first { $0.id == selected } ?? list.first
        return HStack(spacing: 16) {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Text("类型").frame(width: 75, alignment: .leading)
                    Text("任务").frame(maxWidth: .infinity, alignment: .leading)
                    Text("PID").frame(width: 48, alignment: .trailing)
                    Text("CPU").frame(width: 70, alignment: .trailing)
                }
                .modifier(DeveloperHead())
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { row in
                            let title = row.tool?.scheme ?? row.tool?.module ?? row.tool?.project ?? row.name
                            Button {
                                selected = row.id
                            } label: {
                                HStack(spacing: 7) {
                                    Text(row.tool?.kind ?? "").font(.system(size: 11.5))
                                        .foregroundStyle(Color.subtle).frame(width: 75, alignment: .leading)
                                    SingleLineText(title).allowsHitTesting(false)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(String(row.id.pid)).foregroundStyle(Color.subtle)
                                        .frame(width: 48, alignment: .trailing)
                                    Text(row.cpuText).minimumScaleFactor(0.82).frame(width: 70, alignment: .trailing)
                                }
                                .lineLimit(1).monospacedDigit()
                                .modifier(TaskHighlight(selected: row.id == current?.id))
                            }
                            .buttonStyle(.plain).help(title)
                        }
                    }
                }
            }
            SideDetail {
                if let current { ProcessDetail(task: current, allowQuit: false).id(current.id) }
            }
        }
    }

    private func records(_ logs: [BuildRecord]) -> some View {
        let current = logs.first { $0.id == recordID } ?? logs.first
        return HStack(spacing: 16) {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Text("工程与方案").frame(maxWidth: .infinity, alignment: .leading)
                    Text("结果").frame(width: 42, alignment: .trailing)
                    Text("开始时间").frame(width: 145, alignment: .trailing)
                }
                .modifier(DeveloperHead())
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(logs) { row in
                            Button {
                                recordID = row.id
                            } label: {
                                HStack(spacing: 9) {
                                    Text(row.kind).foregroundStyle(Color.subtle).font(.system(size: 11.5)).fixedSize()
                                    SingleLineText(row.title).allowsHitTesting(false)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(row.status)
                                        .fontWeight(row.status == "失败" ? .bold : .regular)
                                        .frame(width: 42, alignment: .trailing)
                                    Text(row.date, format: .dateTime.month().day().hour().minute())
                                        .font(.system(size: 11.5)).foregroundStyle(Color.subtle).monospacedDigit()
                                        .minimumScaleFactor(0.88).frame(width: 145, alignment: .trailing)
                                }
                                .lineLimit(1).modifier(TaskHighlight(selected: row.id == current?.id))
                            }
                            .buttonStyle(.plain).help(row.title)
                        }
                    }
                }
            }
            SideDetail {
                if let current {
                    RecordDetail(
                        record: current,
                        compare: {
                            recordID = current.id
                            scope = 3
                        }, review: review, canReview: canReview
                    )
                    .id(current.id)
                }
            }
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tools = center.rows.filter { $0.tool != nil }
        let services = tools.filter { $0.tool?.isService == true }
        let active = tools.filter { $0.tool?.isService == false }
        let list = (scope == 0 ? active : services).filter { $0.matches(term) }
        let logs = center.logs.filter { (scope != 2 || !failedOnly || $0.status == "失败") && $0.matches(term) }
        VStack(spacing: 10) {
            TaskControls(
                options: ["任务 \(active.count)", "服务 \(services.count)", "近期记录 \(center.logs.count)", "构建对照"],
                selected: $scope, search: $query, prompt: "搜索工程、方案或任务",
                filterTitle: "仅显示失败", filter: scope == 2 ? $failedOnly : nil
            ) { refresh = UUID() }
            Group {
                if scope >= 2 {
                    if logs.isEmpty {
                        emptyHistory
                    } else if scope == 3, let current = logs.first(where: { $0.id == recordID }) ?? logs.first {
                        BuildComparison(
                            records: center.logs, matching: logs, selected: current,
                            pick: { row in
                                if !row.matches(term) { query = "" }
                                recordID = row.id
                            }, review: review, canReview: canReview)
                    } else {
                        records(logs)
                    }
                } else if list.isEmpty {
                    VStack(spacing: 8) {
                        TaskEmpty(
                            symbol: .job,
                            message: !term.isEmpty
                                ? "没有匹配的任务"
                                : (center.failed
                                    ? "进程读取失败，请重试" : (scope == 0 ? "当前没有检测到构建、编译或测试任务" : "当前没有检测到 Xcode 服务"))
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        if term.isEmpty {
                            HStack(spacing: 12) {
                                Button("查看近期记录") { scope = 2 }
                                    .buttonStyle(TaskLink(emphasized: !center.logs.isEmpty || !center.needsDocuments))
                                if center.needsDocuments && center.logs.isEmpty && center.logNotice != nil {
                                    documentAction
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    jobs(list)
                }
            }
            .font(.system(size: 12.5))
            HStack(spacing: 10) {
                if scope >= 2 {
                    let path = (center.root.path as NSString).abbreviatingWithTildeInPath
                    ToolMark(kind: .folder)
                    if center.buildSources.count > 1 {
                        Menu {
                            ForEach(center.buildSources) { location in
                                Button(location.origin.rawValue + "  ·  " + location.shortPath) {
                                    changeDirectory(to: location.url)
                                }
                            }
                        } label: {
                            Text(center.sourceLabel)
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("自动汇总构建记录。选择其中一个目录可以单独查看。")
                    } else if !center.usesCustomDirectory && center.buildSources.isEmpty {
                        Text("自动查找 · Xcode 设置、当前任务和本机索引").fixedSize()
                    } else {
                        Text(center.sourceLabel).fixedSize()
                        SingleLineText(path).textSelection(.enabled)
                    }
                    Spacer(minLength: 2)
                    if !center.logs.isEmpty && center.logNotice != nil {
                        Text("部分记录未能读取").fixedSize()
                    } else if center.logs.count == 200 {
                        Text("最近 200 条").fixedSize()
                    }
                    if center.needsDocuments && !center.logs.isEmpty { documentAction }
                    if center.usesCustomDirectory {
                        Button("恢复自动查找") { changeDirectory(to: nil) }
                            .fixedSize().help("自动查找构建记录，不更改 Xcode 设置")
                    }
                    if !center.needsDocuments || !center.logs.isEmpty {
                        Button("选择目录", action: chooseFolder).fixedSize()
                            .help("\(AppBrand.name) 会记住选择的构建目录")
                    }
                } else {
                    Text(scope == 0 ? "当前用户的 Xcode 与工具链任务" : "开发环境与常驻服务")
                    Spacer()
                    Button(center.sourceLabel) { scope = 2 }.fixedSize()
                        .help("查看构建目录和近期记录")
                    Text("每 2 秒刷新")
                }
            }
            .modifier(TaskFoot()).buttonStyle(TaskLink())
        }
        .modifier(TaskCard())
        .onChange(of: scope) {
            selected = nil
            if scope < 2 { recordID = nil }
        }
        .background(TaskVisibility(visible: $visible).frame(width: 0, height: 0))
        .task(id: TaskRefresh(request: refresh, visible: visible)) {
            // Entering the page or pressing Refresh should fill the table even if
            // window occlusion has not settled. Losing visibility never starts a new scan.
            guard visible || lastRequestID != refresh else { return }
            lastRequestID = refresh
            await center.watch(xcode: true, continuous: visible)
        }
    }
}
