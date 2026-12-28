import SwiftUI

enum ToolTab: Int, CaseIterable {
    case ports, run, away, writes, automation
    var title: String { ["端口地图", "等它跑完", "离席记录", "写入追踪", "自动化"][rawValue] }
    var symbol: String { ["point.3.connected.trianglepath.dotted", "flag.checkered", "door.left.hand.open", "internaldrive", "bolt.horizontal.circle"][rawValue] }
}

extension Monitor {
    var runningTools: Int {
        (runWatch.active != nil ? 1 : 0) + (awayWatch.isRunning ? 1 : 0) + (writeTracker.isRunning ? 1 : 0)
            + (automation.engine.needsSamples ? 1 : 0)
    }
    var toolBusy: Bool { runningTools > 0 || runFinished }
    func locate(_ process: WatchedProcess) {
        let target = RunningID(pid: process.pid, start: timeval(
            tv_sec: Int(process.started / 1_000_000), tv_usec: Int32(process.started % 1_000_000)))
        select(.tasks, locating: target)
    }
    func openRun(process: WatchedProcess) { prepareRun(process) }
    func openRun(task: RunningTask) { prepareRun(WatchedProcess.matching(task)) }

    private func prepareRun(_ target: WatchedProcess?) {
        if runWatch.active == nil {
            runSelectionLost = target == nil
            runTarget = target
            runHistoryVisible = false
        }
        openTool(.run)
    }
    func openTool(_ tab: ToolTab) {
        toolTab = tab
        if feature != .tools || !showingContent || inspecting { select(.tools) }
    }
}

struct ToolsPage: View {
    let model: Monitor
    @Namespace private var rail
    @State private var hover: ToolTab?
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                Text("工具").font(.system(size: 22, weight: .bold)).padding(.trailing, 10)
                if model.runningTools > 0 {
                    HStack(spacing: 6) {
                        Circle().fill(Color.sunny).frame(width: 8, height: 8)
                        Text("\(model.runningTools) 项进行中")
                            .foregroundStyle(Color.subtle).fontWeight(.medium)
                    }
                }
                Spacer()
                ForEach(ToolTab.allCases, id: \.self) { tab in
                    let active = model.toolTab == tab
                    Button {
                        withAnimation(model.reduce ? nil : .snappy(duration: 0.24)) {
                            model.toolTab = tab
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.symbol).font(.system(size: 14, weight: .semibold))
                            Text(tab.title).font(.system(size: 14, weight: .semibold)).fixedSize()
                        }
                        .frame(width: 113, height: 36)
                        .foregroundStyle(active ? .white : Color.onSurface)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 12).fill(Color.onSurface)
                                    .matchedGeometryEffect(id: "tab", in: rail)
                            } else if hover == tab {
                                RoundedRectangle(cornerRadius: 12).fill(Color.canvasBase)
                            }
                        }.contentShape(Rectangle())
                    }
                    .onHover { hover = $0 ? tab : nil }
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(.horizontal, 24).frame(height: 71).background(CleanupSurface())
            Group {
                switch model.toolTab {
                case .run: RunPanel(model: model)
                case .ports: LocalPortsPanel(model: model)
                case .away: AwayPanel(model: model)
                case .writes: WritePanel(model: model)
                case .automation: AutomationPanel(model: model)
                }
            }
            .id(model.toolTab).transition(.opacity)
            .frame(width: 816, height: 335)
            .frame(width: 868, height: 381).background(CleanupSurface())
        }
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress()).frame(width: 868, height: 468)
    }
}

struct ToolFooter: View {
    let model: Monitor
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "info.circle")
            switch model.toolTab {
            case .run:
                Text("只看进程是否退出，任务结果请在原应用查看。")
                Spacer()
                Button {
                    withAnimation(model.reduce ? nil : .smooth(duration: 0.2)) {
                        model.runHistoryVisible.toggle()
                        model.runFinished = false
                    }
                } label: {
                    Label(model.runHistoryVisible ? "返回等待" : "本次记录  \(model.runWatch.history.count)",
                          systemImage: model.runHistoryVisible ? "arrow.left" : "clock.arrow.circlepath")
                        .fontWeight(.semibold).foregroundStyle(Color.onSurface)
                }.buttonStyle(SoftPress())
            case .ports:
                Text("输入 :3000 精确查端口，点 PID 复制编号。")
                Spacer()
                Text("当前用户  ·  仅监听中的 TCP")
            case .writes:
                Text("仅统计当前用户可读进程，写入量不等于 SSD 物理写入量。")
                Spacer()
                Button {
                    if model.automation.draft == nil { model.automation.begin(.example(.write)) }
                    model.openTool(.automation)
                } label: {
                    Label(model.automation.draft == nil ? "设置写入规则" : "继续编辑规则", systemImage: "bolt.horizontal.circle")
                        .fontWeight(.semibold).foregroundStyle(Color.onSurface)
                }.buttonStyle(SoftPress())
            case .automation:
                if model.automation.historyVisible {
                    Text("本次运行最多保留 80 条，退出后清空。")
                } else if model.automation.draft != nil {
                    Text("读数恢复后才会再次触发。锁屏和休眠期间暂停。")
                } else {
                    Text("规则启用后，关闭主窗口仍会采样。")
                }
                Spacer()
                if model.automation.draft == nil {
                    Button {
                        withAnimation(model.reduce ? nil : .smooth(duration: 0.2)) {
                            model.automation.historyVisible.toggle()
                        }
                    } label: {
                        Label(model.automation.historyVisible ? "返回规则" : "运行记录  \(model.automation.receipts.count)",
                              systemImage: model.automation.historyVisible ? "arrow.left" : "clock.arrow.circlepath")
                            .fontWeight(.semibold).foregroundStyle(Color.onSurface)
                    }.buttonStyle(SoftPress())
                }
            case .away:
                Text("亮屏和唤醒也可能由系统触发。")
                Spacer()
                Text("退出 Undula 后清空")
            }
        }
        .padding(.horizontal, 8).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
    }
}
