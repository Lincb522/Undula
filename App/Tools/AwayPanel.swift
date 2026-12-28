import SwiftUI

private extension AwayWatch.Group {
    var title: String {
        switch self {
        case .mac: "Mac"
        case .screen: "屏幕"
        case .session: "会话"
        case .power: "电源"
        case .disk: "磁盘"
        }
    }

    var icon: String {
        switch self {
        case .mac: "desktopcomputer"
        case .screen: "sun.max"
        case .session: "person.crop.circle"
        case .power: "powerplug"
        case .disk: "externaldrive"
        }
    }

    var scope: String {
        switch self {
        case .mac: "系统睡眠和唤醒"
        case .screen: "熄屏和亮屏，系统也能唤醒屏幕"
        case .session: "当前用户会话切到后台或回到前台"
        case .power: "接入或断开外接电源"
        case .disk: "磁盘卷挂载和卸载，不读取卷名或文件"
        }
    }
}

private extension AwayWatch.Kind {
    var title: String {
        switch self {
        case .sleep: "Mac 进入睡眠"
        case .wake: "Mac 唤醒"
        case .screenSleep: "屏幕熄灭"
        case .screenWake: "屏幕亮起"
        case .sessionInactive: "当前会话切到后台"
        case .sessionActive: "当前会话回到前台"
        case .plugged: "接入外接电源"
        case .unplugged: "断开外接电源"
        case .mount: "磁盘卷已挂载"
        case .unmount: "磁盘卷已卸载"
        }
    }
}

struct AwayPanel: View {
    let model: Monitor
    private var watch: AwayWatch { model.awayWatch }
    @State private var confirm = false
    @State private var replacing = false

    var body: some View {
        HStack(spacing: 28) {
            controls
            if watch.entries.isEmpty {
                scope
            } else {
                AwayTimeline(watch: watch)
            }
        }
        .frame(width: 816, height: 335)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress()).lineLimit(1)
        .alert(replacing ? "开始新记录？" : "清空本次记录？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button(replacing ? "清空并开始" : "清空", role: .destructive) {
                if replacing { start() } else { watch.clear() }
            }
        } message: {
            Text("本次记录清空后无法恢复。")
        }
    }

    private func start() {
        let now = Date()
        watch.start(at: now, external: PowerReading.read(at: now).externalPower)
    }

    private var controls: some View {
        let running = watch.isRunning
        let ended = watch.endedAt != nil
        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(running ? Color.sunny : Color.subtle.opacity(0.42)).frame(width: 8, height: 8)
                Text(running ? "记录中" : ended ? "已结束" : "未开始").fontWeight(.semibold)
                Spacer()
                Text("退出后清空").foregroundStyle(Color.subtle).font(.system(size: 12))
            }
            Spacer()
            AwayDesk(active: running)
            Spacer()
            VStack(spacing: 9) {
                timestamp("开始", watch.startedAt)
                timestamp("结束", watch.endedAt)
            }
            Spacer()
            HStack(spacing: 10) {
                Button {
                    if running {
                        watch.stop()
                    } else if ended && !watch.entries.isEmpty {
                        replacing = true
                        confirm = true
                    } else {
                        start()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: running ? "stop.fill" : ended ? "arrow.clockwise" : "play.fill")
                        Text(running ? "结束记录" : ended ? "重新记录" : "开始记录")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 43)
                    .foregroundStyle(running ? Color.onSurface : .white)
                    .background(running ? Color.sunny : .onSurface, in: .rect(cornerRadius: 14))
                }
                if ended {
                    Button {
                        replacing = false
                        confirm = true
                    } label: {
                        Image(systemName: "trash").font(.system(size: 14, weight: .semibold))
                            .frame(width: 43, height: 43).background(.white, in: .rect(cornerRadius: 14))
                    }.accessibilityLabel("清空记录").help("清空记录")
                }
            }
        }
        .padding(20).frame(width: 256, height: 335)
        .background(Color.canvasBase, in: .rect(cornerRadius: 20))
    }

    private func timestamp(_ name: String, _ date: Date?) -> some View {
        HStack {
            Text(name).foregroundStyle(Color.subtle)
            Spacer()
            Text(date.map { ChargeClock.stamp($0, seconds: true) } ?? "—")
                .monospacedDigit().fontWeight(.medium).fixedSize()
        }
    }

    private var scope: some View {
        VStack(spacing: 0) {
            HStack {
                Text(watch.isRunning ? "还没有变化" : watch.endedAt == nil ? "记录范围" : "这段时间没有收到事件")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Label("只记事件和时间", systemImage: "lock").foregroundStyle(Color.subtle)
            }.frame(height: 37)
            Spacer()
            ForEach(AwayWatch.Group.allCases, id: \.self) { group in
                HStack(spacing: 13) {
                    awayIcon(group)
                    Text(group.title).fontWeight(.semibold).frame(width: 55, alignment: .leading)
                    Text(group.scope).foregroundStyle(Color.subtle).fixedSize()
                    Spacer()
                }.frame(height: 57)
                .overlay(alignment: .top) {
                    if group != .mac { Color.separatorLine.frame(height: 1).padding(.leading, 47) }
                }
            }
        }
    }
}

private func awayIcon(_ group: AwayWatch.Group) -> some View {
    Image(systemName: group.icon).font(.system(size: 15, weight: .medium))
        .frame(width: 34, height: 34)
        .background(Color.canvasBase, in: .rect(cornerRadius: 11)).accessibilityHidden(true)
}

private struct AwayTimeline: View {
    let watch: AwayWatch
    @State private var filter: AwayWatch.Group?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var rail

    var body: some View {
        let rows = watch.entries.filter { filter == nil || $0.kind.group == filter }
        VStack(spacing: 11) {
            HStack(spacing: 3) {
                tab(nil)
                ForEach(AwayWatch.Group.allCases, id: \.self) { tab($0) }
                Spacer()
                Text(filter != nil ? "\(rows.count) / \(watch.entries.count) 条"
                     : watch.clipped ? "最近 \(AwayWatch.limit) 条" : "共 \(rows.count) 条")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
            }.frame(height: 37)
            if rows.isEmpty {
                Text("没有\(filter?.title ?? "")事件").foregroundStyle(Color.subtle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { entry in
                            HStack(spacing: 12) {
                                awayIcon(entry.kind.group)
                                Text(entry.kind.title).font(.system(size: 14, weight: .semibold))
                                if entry.count > 1 {
                                    Text("\(entry.count) 次通知").font(.system(size: 12)).foregroundStyle(Color.subtle)
                                        .help("两秒内的同类通知合并显示，时间取第一条。")
                                }
                                Spacer()
                                Text(ChargeClock.stamp(entry.date, seconds: true))
                                    .monospacedDigit().foregroundStyle(Color.subtle).fixedSize()
                            }
                            .frame(height: 57)
                            .overlay(alignment: .bottom) {
                                if entry.id != rows.last?.id { Color.separatorLine.frame(height: 1).padding(.leading, 46) }
                            }
                            .help(entry.kind.group.scope)
                        }
                    }.padding(.trailing, 14)
                }.id(filter)
            }
        }
    }

    private func tab(_ category: AwayWatch.Group?) -> some View {
        let selected = filter == category
        return Button {
            withAnimation(reduce ? nil : .snappy(duration: 0.21)) { filter = category }
        } label: {
            Text(category?.title ?? "全部").fontWeight(.semibold)
                .frame(width: 56, height: 33)
                .foregroundStyle(selected ? .white : Color.subtle)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 11).fill(Color.onSurface)
                            .matchedGeometryEffect(id: "category", in: rail)
                    }
                }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A parked laptop and a cup. Only the start/stop transition animates.
private struct AwayDesk: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack {
            Circle().fill(Color.sunny).frame(width: 100, height: 100)
                .offset(x: active ? -20 : 14, y: active ? -7 : 0)
            Canvas { context, _ in
                let ink = GraphicsContext.Shading.color(Color.onSurface)
                func block(_ rect: CGRect, corner: CGFloat, fill: GraphicsContext.Shading) {
                    context.fill(Path(roundedRect: rect, cornerRadius: corner), with: fill)
                }
                // Bezel, display and lower case.
                block(CGRect(x: 18, y: 29, width: 115, height: 75), corner: 9, fill: ink)
                block(CGRect(x: 22, y: 33, width: 107, height: 67), corner: 5, fill: .color(.white))
                block(CGRect(x: 8, y: 99, width: 135, height: 7), corner: 3.5, fill: ink)
                block(CGRect(x: 63, y: 99, width: 25, height: 3), corner: 1.5, fill: .color(.canvasBase))
                let handle = Path(ellipseIn: CGRect(x: 150, y: 76, width: 21, height: 20))
                context.stroke(handle, with: ink, lineWidth: 4)
                block(CGRect(x: 121, y: 72, width: 40, height: 34), corner: 10, fill: ink)
                block(CGRect(x: 121, y: 70, width: 40, height: 13), corner: 4, fill: ink)
                block(CGRect(x: 125, y: 74, width: 32, height: 28), corner: 7, fill: .color(.white))
                block(CGRect(x: 125, y: 74, width: 32, height: 12), corner: 1, fill: .color(.white))
            }
            PulseMark().frame(width: 32, height: 32).offset(x: -15, y: 5)
            Image(systemName: "wind").font(.system(size: 18, weight: .semibold))
                .rotationEffect(.degrees(-90)).offset(x: 53, y: active ? -13 : -8).opacity(active ? 1 : 0)
        }
        .frame(width: 180, height: 120).accessibilityHidden(true)
        .animation(reduce ? nil : .smooth(duration: 0.35), value: active)
    }
}
