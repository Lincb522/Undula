import SwiftUI

struct UndulaSwitch: ToggleStyle {
    var showLabel = false
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                if showLabel { configuration.label }
                knob(configuration.isOn)
            }.contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }

    private func knob(_ isOn: Bool) -> some View {
        ZStack {
            Capsule().fill(isOn ? Color.sunny : Color.separatorLine)
            Circle().fill(isOn ? Color.onSurface : .white)
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                .frame(width: 18, height: 18).offset(x: isOn ? 9 : -9)
        }
        .frame(width: 42, height: 24).frame(height: 32)
        .animation(reduce ? nil : .snappy(duration: 0.23, extraBounce: 0.06), value: isOn)
    }
}

private struct Choices<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let values: [Option]
    var label: (Option) -> String
    @Namespace private var rail
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { value in
                let active = value == selection
                Button { selection = value } label: {
                    Text(label(value)).font(.system(size: 12.5, weight: .semibold)).fixedSize()
                        .foregroundStyle(active ? Color.white : Color.subtle)
                        .padding(.horizontal, 10).frame(minWidth: 55, minHeight: 29)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 9).fill(Color.onSurface)
                                    .matchedGeometryEffect(id: "rail", in: rail)
                            }
                        }.contentShape(Rectangle())
                }
                .buttonStyle(SoftPress()).accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 12))
        .animation(reduce ? nil : .snappy(duration: 0.24), value: selection)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

private struct PreferenceLine<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var control: () -> Control
    @Environment(\.isEnabled) var enabled
    init(_ title: String, _ detail: String = "", @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control
    }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold)).fixedSize()
                if !detail.isEmpty {
                    SingleLineText(detail).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize()
        }
        .opacity(enabled ? 1 : 0.44)
    }
}

private struct SettingsLink: View {
    let label: String
    let icon: String
    var emphasize = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11.5, weight: .bold))
                Text(label).font(.system(size: 13, weight: .semibold)).fixedSize()
            }
            .foregroundStyle(Color.onSurface)
            .padding(.horizontal, 14).frame(height: 34)
            .background(emphasize ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 11))
        }.buttonStyle(SoftPress())
    }
}

struct PreferenceFooter: View {
    let model: Monitor
    var body: some View {
        HStack {
            Button { model.closeSettings() } label: {
                Label("返回" + (model.inspecting ? "回看" : model.feature.title), systemImage: "arrow.left")
                    .padding(.horizontal, 13).frame(height: 32)
                    .background(Color.white, in: .rect(cornerRadius: 11))
            }.buttonStyle(SoftPress()).keyboardShortcut(.cancelAction)
            Spacer()
            if model.preferencePane != .developer {
                Text(model.preferencePane == .permissions ? "授权结果以系统反馈为准" : "更改自动保存").foregroundStyle(Color.subtle)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 5).font(.system(size: 12.5, weight: .medium))
    }
}

struct PreferenceCenter: View {
    @Bindable var model: Monitor
    @Namespace private var navigation
    @State private var hover: PreferencePane?
    @State private var eraseDay = false
    @State private var disableDay = false
    private var prefs: ExperiencePreferences { model.prefs }
    private var section: PreferencePane { model.preferencePane }
    private var motion: Animation? { model.reduce ? nil : .snappy(duration: 0.27) }
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("设置").font(.system(size: 22, weight: .bold)).padding(.leading, 14)
                    .padding(.top, 7).padding(.bottom, 10)
                ForEach(PreferencePane.allCases) { pane in
                    let current = pane == section
                    Button { withAnimation(motion) { model.preferencePane = pane } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: pane.icon).frame(width: 22)
                                .font(.system(size: 16, weight: .medium))
                            Text(pane.rawValue).font(.system(size: 14, weight: .semibold)).fixedSize()
                            Spacer(minLength: 0)
                            if current { Circle().fill(Color.sunny).frame(width: 7, height: 7) }
                        }
                        .foregroundStyle(current ? .white : Color.onSurface)
                        .padding(.horizontal, 14).frame(height: 35)
                        .background {
                            if current {
                                RoundedRectangle(cornerRadius: 14).fill(Color.onSurface)
                                    .matchedGeometryEffect(id: "selected", in: navigation)
                            } else if hover == pane {
                                RoundedRectangle(cornerRadius: 14).fill(Color.canvasBase)
                            }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .onHover { hover = $0 ? pane : nil }
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "power").frame(width: 22)
                        Text("完全退出").fixedSize()
                        Spacer(minLength: 0)
                        Text("⌘Q").font(.value(12)).fixedSize()
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
                    .padding(.horizontal, 14).frame(height: 40)
                }.buttonStyle(QuietButton())
            }
            .padding(12).frame(width: 212, height: 468).modifier(SurfaceStyle())
            ZStack {
                pages.id(section)
                    .transition(model.reduce ? .identity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 12)), removal: .opacity))
            }
            .frame(width: 584, height: 410)
            .frame(width: 640, height: 468)
            .modifier(SurfaceStyle())
        }
        .foregroundStyle(Color.onSurface)
        .toggleStyle(UndulaSwitch())
    }

    @ViewBuilder private var pages: some View {
        @Bindable var options = prefs
        VStack(alignment: .leading, spacing: 0) {
            if ![.readouts, .shortcuts, .permissions, .developer].contains(section) {
                HStack {
                    Text(section.rawValue).font(.system(size: 21, weight: .bold)).fixedSize()
                    Spacer()
                    if section == .general, let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                        SingleLineText(AppBrand.name + "  " + version, alignment: .trailing)
                            .font(.value(13)).foregroundStyle(Color.subtle)
                    }
                    if section == .monitor {
                        SettingsLink(label: "引擎与洞察", icon: "waveform.path") { model.openInsights() }
                    }
                    if section == .tasks {
                        Text("布局示例").font(.system(size: 12)).foregroundStyle(Color.subtle)
                        SettingsLink(label: "打开任务管理", icon: "arrow.up.right") { model.select(.tasks) }
                    }
                }
                .padding(.bottom, 20)
            }
            switch section {
            case .general: general
            case .monitor:
                choice("前台采样间隔", "主窗口可见或面板展开时", $model.interval, [1, 2, 5], "秒")
                rule
                choice("后台采样间隔", "不快于前台，记录期间固定为 1 秒", $options.background, [3, 4, 5], "秒")
                rule
                choice("概览时间范围", "立即应用，下次启动沿用", Binding(
                    get: { prefs.historyMinutes }, set: { prefs.historyMinutes = $0; model.span = $0 * 60 }
                ), [1, 5, 15], "分钟")
                rule
                flag("概览时间刻度", "按住刻度拖动，同步查看四张卡片的历史读数。", $options.ruler)
                rule
                choice("默认记录时长", "可在开始记录前单独调整", $options.recordMinutes, [5, 15, 30, 60], "分钟")
                rule
                flag("实时活动", "开始性能记录时请求显示，取决于系统支持和授权。", $model.liveEnabled)
            case .panel:
                panel
            case .shortcuts:
                ShortcutPreferences(store: model.shortcuts)
            case .readouts:
                ReadoutOptions(model: model)
            case .tasks:
                TaskSample(grouped: prefs.taskTree, compact: prefs.compactTasks, expanded: prefs.taskFocus)
                    .animation(motion, value: prefs.taskTree)
                    .animation(motion, value: prefs.compactTasks)
                    .animation(motion, value: prefs.taskFocus)
                Spacer()
                PreferenceLine("默认显示", "分组时可以展开父进程，查看子进程。") {
                    Choices(title: "默认显示", selection: $options.taskTree, values: [false, true]) {
                        $0 ? "分组" : "平铺"
                    }
                }
                rule
                PreferenceLine("行间距") {
                    Choices(title: "行间距", selection: $options.compactTasks, values: [false, true]) {
                        $0 ? "紧凑" : "宽松"
                    }
                }
                rule
                flag("进入时展开窗口", "按 ⇧⌘F 切换大小，按 Esc 收起。", $options.taskFocus)
            case .permissions:
                PermissionGuide(model: model)
            case .developer:
                DeveloperView()
            case .privacy:
                PreferenceLine("24 小时时间轴", "整机读数只存本机，不保存进程名和工程名。") {
                    HStack(spacing: 14) {
                        if model.dayLog.enabled {
                            Button("清空") { disableDay = false; eraseDay = true }
                                .buttonStyle(SoftPress()).fontWeight(.medium)
                        }
                        Toggle("记录时间轴", isOn: Binding(
                            get: { model.dayLog.enabled },
                            set: { if $0 { model.dayLog.setEnabled(true) } else { disableDay = true; eraseDay = true } }))
                    }
                }
                .alert(disableDay ? "关闭并清空时间轴？" : "清空时间轴？", isPresented: $eraseDay) {
                    Button("取消", role: .cancel) {}
                    Button(disableDay ? "关闭并清空" : "清空", role: .destructive) {
                        if disableDay { model.dayLog.setEnabled(false) } else { model.dayLog.clear() }
                        model.dayRange = nil
                        model.dayOrigin = nil
                    }
                } message: { Text("保留最近 15 分钟的实时读数、充电记录和手动保存的性能记录。") }
                rule
                flag("后台保留硬件读数", "回看最近 15 分钟的 GPU、磁盘和温度。关闭主窗后仍会采样，可能增加耗电。", $model.extraHistory)
                rule
                flag("在回看中标注活跃进程", "仅暂存当前用户 CPU 占用最高的进程名和占用率，关闭即清空。", $model.hintEnabled)
                rule
                flag("本机键鼠统计", "每日合计保留 30 天，不记录键码或输入内容。暂停会同时关闭距离统计。", Binding(
                    get: { model.usage.enabled }, set: { model.usage.setEnabled($0) }))
                rule
                flag("鼠标移动和滚动距离", "只保留累计距离，不保存坐标。", Binding(
                    get: { model.usage.distanceEnabled }, set: { model.usage.setDistanceEnabled($0) }))
                    .disabled(!model.usage.enabled)
                Spacer()
                HStack {
                    SettingsLink(label: "查看或清除键鼠记录", icon: "arrow.up.right") { model.select(.usage) }
                    Spacer()
                    SettingsLink(label: "管理充电记录", icon: "arrow.up.right") { model.openCharges() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var general: some View {
        @Bindable var options = prefs
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Undula 使用引导").font(.system(size: 17, weight: .bold))
                    Button { model.replayGuide() } label: {
                        Label("重播引导", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.white)
                            .padding(.horizontal, 14).frame(height: 34)
                            .background(Color.onSurface, in: .rect(cornerRadius: 11))
                    }.buttonStyle(SoftPress()).padding(.top, 5)
                }.fixedSize().padding(.leading, 23)
                Spacer()
                BeatArtwork().frame(width: 273)
            }
            .frame(height: 152).background(Color.sunny).clipShape(.rect(cornerRadius: 18))
            Spacer()
            PreferenceLine("启动时打开", "下次启动时进入所选页面。") {
                Menu {
                    ForEach(Feature.allCases) { item in
                        Button {
                            prefs.startPage = item
                        } label: {
                            if prefs.startPage == item { Label(item.title, systemImage: "checkmark") }
                            else { Text(item.title) }
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text(prefs.startPage.title)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14).frame(height: 34).background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .padding(.horizontal, 12).frame(height: 34).background(Color.canvasBase, in: .rect(cornerRadius: 11))
            }
            rule
            PreferenceLine("启动动画", model.reduce ? "系统已开启减少动态效果。" : "播放时单击窗口即可跳过。") {
                HStack(spacing: 16) {
                    SettingsLink(label: "预览", icon: "play.fill") { model.playSignature() }
                    Toggle("启动动画", isOn: $options.launchMotion).labelsHidden()
                }
            }.disabled(model.reduce)
            rule
            PreferenceLine("关闭主窗口时", closeNote) {
                Choices(title: "关闭主窗口时", selection: $options.closeBehavior, values: CloseBehavior.allCases) {
                    $0.title
                }
            }
        }
    }

    private var closeNote: String {
        switch prefs.closeBehavior {
        case .ask: "点关闭按钮或按 ⌘W 时选择。"
        case .background: "继续监测，可从菜单栏重新打开主窗口。"
        case .quit: "停止监测并退出 Undula。"
        }
    }

    private var placement: Binding<DockMode> {
        Binding(get: { model.mode }, set: { position in
            switch position {
            case .top: model.action(.attach)
            case .floating: model.action(.detach)
            case .hidden: model.action(.hide)
            }
        })
    }
    private var panel: some View {
        @Bindable var options = prefs
        return VStack(alignment: .leading, spacing: 0) {
            PreferenceLine("显示位置", "随时用 ⌘2 或 ⌘3 切换") {
                Choices<DockMode>(title: "显示位置", selection: placement, values: [.top, .floating, .hidden]) { mode in
                    switch mode {
                    case .top: "刘海"
                    case .floating: "悬浮窗"
                    case .hidden: "隐藏"
                    }
                }
            }
            rule
            flag("悬停展开刘海", "关闭后仍可点击展开。", $model.hoverEnabled)
            rule
            choice("悬停多久后展开", "", $options.hoverDelay, [70, 165, 350], "毫秒").disabled(!model.hoverEnabled)
            rule
            choice("移开多久后收起", "", $options.closeDelay, [180, 340, 800], "毫秒")
            rule
            flag("跟随负载切换指标", "高负载、内存压力、过热或低电量时临时切换。", $model.adaptiveEnabled)
            rule
            flag("悬浮窗置顶", "保持在普通应用窗口上方。", Binding(
                get: { prefs.alwaysOnTop }, set: { prefs.alwaysOnTop = $0; model.changePanelLevel() }))
        }
    }

    private var rule: some View {
        Group {
            Spacer(minLength: 4)
            Rectangle().fill(Color.separatorLine).frame(height: 1)
            Spacer(minLength: 4)
        }
    }
    private func flag(_ title: String, _ note: String, _ value: Binding<Bool>) -> some View {
        PreferenceLine(title, note) { Toggle(title, isOn: value).labelsHidden() }
    }
    private func choice(_ title: String, _ note: String, _ value: Binding<Int>, _ list: [Int], _ unit: String) -> some View {
        PreferenceLine(title, note) {
            Choices(title: title, selection: value, values: list) { "\($0) " + unit }
        }
    }
}

private struct TaskSample: View {
    let grouped: Bool
    let compact: Bool
    let expanded: Bool
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: compact ? 3 : 9) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 8) {
                        if grouped {
                            if i == 0 { Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)) }
                            else { Image(systemName: "arrow.turn.down.right").foregroundStyle(Color.subtle).padding(.leading, 14) }
                        }
                        Text(["Xcode", "XCBuildService", "swift-frontend"][i])
                        Spacer()
                        if expanded { Text(["24 线程", "12 线程", "5 线程"][i]).foregroundStyle(Color.subtle).padding(.trailing, 32) }
                        Text(["18%", "12%", "9%"][i]).font(.value(13))
                    }.padding(.horizontal, 13).frame(height: compact ? 22 : 28)
                        .background(i == 0 ? Color.sunny : Color.white, in: .rect(cornerRadius: 8))
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .padding(10).frame(width: expanded ? 540 : 370)
            .background(Color.white, in: .rect(cornerRadius: 14))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 4)
        }
        .frame(maxWidth: .infinity, minHeight: 154, maxHeight: 154)
        .background(Color.canvasBase, in: .rect(cornerRadius: 18))
        .accessibilityHidden(true)
    }
}

private struct BeatArtwork: View {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 3.2) {
            ForEach(0..<33, id: \.self) { i in
                let x = Double(i) / 32
                let h = 12 + (sin(x * 11.8 + (hovering ? 0.9 : 0.0)) + 1) * (18 + 34 * x)
                Capsule().fill(Color.onSurface)
                    .frame(width: 5.6, height: h)
                    .offset(y: 17 * sin(x * 9 + (hovering ? 2.5 : 1.0)))
                    .animation(reduce ? nil : .spring(duration: 0.37, bounce: 0.2).delay(x * 0.18), value: hovering)
            }
        }
        .rotationEffect(.degrees(16)).frame(maxHeight: .infinity)
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .accessibilityHidden(true)
    }
}
