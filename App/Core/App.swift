import AppKit
import IOKit.ps
import SwiftUI

final class PlateWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // AppKit disables the standard performClose: command on a borderless window.
    override func performClose(_ sender: Any?) {
        guard delegate?.windowShouldClose?(self) ?? true else { return }
        close()
    }
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.24 }
}
final class Ghost: NSPanel {
    var restsOnBezel = false
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        restsOnBezel ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
final class FirstClick: NSHostingView<Surface> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var tracker: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracker == nil {
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
                userInfo: nil)
            addTrackingArea(area)
            tracker = area
        }
    }
    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === tracker { rootView.model.hover(true) } else { super.mouseEntered(with: event) }
    }
    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === tracker { rootView.model.hover(false) } else { super.mouseExited(with: event) }
    }
}

struct SamplingPolicy: Equatable {
    let dashboardOpen: Bool
    let exposed: Bool
    let panelShown: Bool
    let expanded: Bool
    let recording: Bool
    let interval: Int
    var menuStats = false
    var hardware = false
    var sensors = false
    var hints = false
    var background = 3
    var statusOpen = false
    var backgroundResident = false

    var cadence: Int? {
        if recording { return 1 }
        if statusOpen { return interval }
        guard dashboardOpen || panelShown || menuStats || backgroundResident else { return nil }
        if dashboardOpen && exposed || panelShown && expanded { return interval }
        // Keep the timeline current when another window covers the dashboard.
        return max(background, interval)
    }
}

@MainActor final class ApplicationController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Monitor()
    var dashboard: NSWindow!
    var panel: Ghost!
    private let sampler = MonitoringEngine()
    private var powerSource: CFRunLoopSource?
    private var hintReader: ProcessReader?
    private var lastHint: LoadHint?
    private var hintDate: Date?
    private var sampling: Task<Void, Never>?
    private var suspended = false
    private var statusItem: NSStatusItem?
    private let trayMenu = NSMenu()
    private var statusWindow: StatusWindow?
    private let quickPanel = QuickPanel()
    private let runBanner = RunBanner()
    private let automationBanner = RunBanner()
    private var deferredFinish: RunWatch.Finish?
    private var dismissedAtEvent: Int?
    private var lastGlyph: TrayGlyph?
    private let trayHint = "单击查看状态，右键打开菜单"
    private var sessionInactive = false
    private var screenLocked = false
    private var quitting = false
    private var backgroundResident = false
    private let trayBackground = NSMenuItem(title: "后台运行", action: #selector(sendToBackground), keyEquivalent: "")
    private var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
    private var compactFrame: CGRect?
    private var floatingPoint: NSPoint?
    var pending: Task<Void, Never>?
    var settle: Task<Void, Never>?
    var origin: NSPoint?
    var hovered = false
    var locked = false
    var mainDisplay: NSScreen? {
        NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil })
            ?? NSScreen.main ?? NSScreen.screens.first
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if isTestHost { return }
        model.recorder.discardOrphans()
        model.automation.engine.connect(.standard)
        let archive = URL.applicationSupportDirectory.appending(path: "Undula/DayHistory", directoryHint: .isDirectory)
        model.dayLog.connect(DayArchive(directory: archive))
        model.runWatch.onFinish = { [weak self] _, reason in
            guard let self, !quitting else { return }
            model.runTarget = nil
            model.runFinished = true
            model.runHistoryVisible = true
            deferredFinish = reason
            showRunFinish()
        }
        model.discardHint = { [weak self] in self?.clearHint() }
        model.action = { [weak self] in self?.act($0) }
        model.drag = { [weak self] a, b, c in self?.drag(a, b, c) }
        model.hover = { [weak self] in self?.hover($0) }
        let menu = NSMenu()
        let item = NSMenuItem()
        let commands = NSMenu()
        commands.addItem(withTitle: "设置", action: #selector(showSettings), keyEquivalent: ",").target = self
        commands.addItem(withTitle: "快捷键设置", action: #selector(openShortcuts), keyEquivalent: "").target = self
        let quick = commands.addItem(withTitle: "快捷操作", action: #selector(openPalette), keyEquivalent: "p")
        quick.keyEquivalentModifierMask = [.shift, .command]
        quick.target = self
        commands.addItem(.separator())
        commands.addItem(withTitle: "显示主窗口", action: #selector(openDash), keyEquivalent: "1").target = self
        commands.addItem(withTitle: "显示或隐藏刘海面板", action: #selector(toggleNotch), keyEquivalent: "2").target = self
        commands.addItem(withTitle: "显示或隐藏悬浮窗", action: #selector(toggleFloating), keyEquivalent: "3").target = self
        commands.addItem(withTitle: "状态小窗", action: #selector(toggleStatus), keyEquivalent: "4").target = self
        commands.addItem(withTitle: "性能记录", action: #selector(showSession), keyEquivalent: "r").target = self
        commands.addItem(withTitle: "引擎与洞察", action: #selector(openInsights), keyEquivalent: "i").target = self
        commands.addItem(withTitle: "24 小时时间轴", action: #selector(openDay), keyEquivalent: "d").target = self
        let rules = commands.addItem(withTitle: "自动化", action: #selector(openRules), keyEquivalent: "a")
        rules.keyEquivalentModifierMask = [.shift, .command]
        rules.target = self
        let snapshots = commands.addItem(withTitle: "进程快照", action: #selector(showSnapshots), keyEquivalent: "m")
        snapshots.keyEquivalentModifierMask = [.shift, .command]
        snapshots.target = self
        let charges = commands.addItem(withTitle: "充电记录", action: #selector(showCharges), keyEquivalent: "b")
        charges.keyEquivalentModifierMask = [.shift, .command]
        charges.target = self
        commands.addItem(withTitle: "负载回看", action: #selector(openReplay), keyEquivalent: "j").target = self
        commands.addItem(withTitle: "记录对比", action: #selector(openComparison), keyEquivalent: "k").target = self
        commands.addItem(withTitle: "关闭窗口", action: #selector(closeDashboard), keyEquivalent: "w").target = self
        commands.addItem(withTitle: "后台运行", action: #selector(sendToBackground), keyEquivalent: "").target = self
        commands.addItem(.separator())
        commands.addItem(withTitle: "完全退出 \(AppBrand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        item.submenu = commands
        menu.addItem(item)
        let edit = NSMenu(title: "编辑")
        let editItem = NSMenuItem()
        for (label, action, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"),
            ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: label, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        menu.addItem(editItem)
        let navigation = NSMenu(title: "查看")
        let navItem = NSMenuItem()
        for page in Feature.allCases {
            let entry = navigation.addItem(
                withTitle: page.title, action: #selector(navigate(_:)), keyEquivalent: String(page.id + 1))
            entry.keyEquivalentModifierMask = [.command, .option]
            entry.target = self
            entry.tag = page.id
        }
        navigation.addItem(.separator())
        let expand = navigation.addItem(withTitle: "展开或收起窗口", action: #selector(zoomWorkspace), keyEquivalent: "f")
        expand.keyEquivalentModifierMask = [.shift, .command]
        expand.target = self
        navItem.submenu = navigation
        menu.addItem(navItem)
        NSApp.mainMenu = menu
        let tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        tray.autosaveName = "Undula.MenuBar"
        tray.isVisible = true
        model.readouts.changed = { [weak self] in self?.updateMenu() }
        tray.button?.setAccessibilityLabel(AppBrand.name)
        tray.button?.toolTip = AppBrand.name + " · " + trayHint
        tray.button?.target = self
        tray.button?.action = #selector(statusItemPressed)
        tray.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        for action in [QuickAction.palette, .tasks, .shortcuts] {
            let entry = trayMenu.addItem(withTitle: action.title, action: #selector(runFromMenu(_:)), keyEquivalent: "")
            entry.representedObject = action.rawValue
            entry.target = self
        }
        trayMenu.addItem(.separator())
        for (label, selector) in [
            ("显示 \(AppBrand.name)", #selector(openDash)), ("切换刘海面板", #selector(toggleNotch)), ("切换悬浮窗", #selector(toggleFloating)),
            ("时间轴", #selector(openDay)), ("引擎与洞察", #selector(openInsights)), ("负载回看", #selector(openReplay)), ("记录对比", #selector(openComparison)), ("进程快照", #selector(showSnapshots)),
            ("充电记录", #selector(showCharges)), ("硬件概览", #selector(showHardware)), ("键鼠统计", #selector(showUsage)),
            ("端口地图", #selector(openPorts)), ("写入追踪", #selector(openWriteTracker)), ("自动化", #selector(openRules)), ("菜单栏图标", #selector(showReadouts)), ("内存清理", #selector(showMemoryCleanup)),
            ("性能记录", #selector(showSession)), ("设置", #selector(showSettings)),
        ] {
            trayMenu.addItem(withTitle: label, action: selector, keyEquivalent: "").target = self
        }
        trayMenu.addItem(.separator())
        trayBackground.target = self
        trayMenu.addItem(trayBackground)
        trayMenu.addItem(withTitle: "完全退出 \(AppBrand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        statusItem = tray
        updateMenu()
        dashboard = PlateWindow(
            contentRect: .init(x: 0, y: 0, width: mainWidth, height: mainHeight),
            styleMask: [.borderless, .closable, .miniaturizable], backing: .buffered, defer: false)
        dashboard.title = AppBrand.name
        dashboard.delegate = self
        dashboard.collectionBehavior.insert(.moveToActiveSpace)
        dashboard.titleVisibility = .hidden
        dashboard.titlebarAppearsTransparent = true
        dashboard.isReleasedWhenClosed = false
        dashboard.isMovableByWindowBackground = false
        dashboard.isOpaque = false
        dashboard.hasShadow = true
        dashboard.backgroundColor = .clear
        dashboard.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: GeometryReader { [model] geometry in
            Dashboard(model: model, liveSize: CGSize(width: max(mainWidth, geometry.size.width),
                                                     height: max(mainHeight, geometry.size.height)))
        }.ignoresSafeArea())
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        dashboard.contentView = host
        dashboard.setContentSize(.init(width: mainWidth, height: mainHeight))
        dashboard.center()
        panel = Ghost(
            contentRect: .init(origin: .zero, size: bigSize), styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        let hosting = FirstClick(rootView: Surface(model: model))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            nc.addObserver(self, selector: #selector(sleeping(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            nc.addObserver(self, selector: #selector(woke(_:)), name: name, object: nil)
        }
        nc.addObserver(
            self, selector: #selector(leaveSession), name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil)
        nc.addObserver(
            self, selector: #selector(returnSession), name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(lockScreen), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(
            self, selector: #selector(unlockScreen), name: .init("com.apple.screenIsUnlocked"), object: nil)
        model.resizeDashboard = { [weak self] wide in self?.resizeDashboard(wide) ?? WorkspaceWindow.normal }
        model.changePanelLevel = { [weak self] in
            guard let self, model.mode == .floating else { return }
            level(false)
        }
        model.shortcuts.onChange = { [weak self] in self?.refreshShortcutMenu() }
        model.shortcuts.activate(GlobalHotKeys { [weak self] id in
            guard let self, let action = model.shortcuts.registeredAction(id) else { return }
            performQuickAction(action)
        })
        model.beginExperience()
        openDash()
        let defaults = UserDefaults.standard
        if let point = defaults.string(forKey: "floatingPoint") { floatingPoint = NSPointFromString(point) }
        let mode = DockMode(rawValue: defaults.string(forKey: "panelMode") ?? "top") ?? .top
        act(mode == .hidden ? .hide : mode == .top ? .attach : .detach)
        listenForPowerChanges()
        startSampler()
    }

    // IOKit notifies even when no chart is visible. Don't wake the full sampler
    // just to observe a charger being connected or the battery reaching its limit.
    private func listenForPowerChanges() {
        let callback: IOPowerSourceCallbackType = { _ in
            Task { @MainActor in
                guard let controller = NSApp.delegate as? ApplicationController, !controller.quitting,
                      controller.model.charges.enabled || controller.model.awayWatch.isRunning, !controller.isTestHost else { return }
                controller.readCharge()
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() {
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func readCharge() {
        let date = Date()
        let reading = PowerReading.read(at: date)
        model.charges.observe(reading, at: date)
        model.awayWatch.power(external: reading.externalPower, at: date)
    }

    private var samplingPolicy: SamplingPolicy {
        let open = dashboard.isVisible && !dashboard.isMiniaturized && !NSApp.isHidden
        let shown = panel.isVisible && model.mode != .hidden
        let detail =
            (open && model.showingContent && model.feature == .hardware && !model.inspecting) || model.start != nil || model.extraHistory
        let menu = model.readouts.chosen
        let engine = model.automation.engine
        let rulesActive = !screenLocked && !sessionInactive && engine.needsSamples
        return SamplingPolicy(
            dashboardOpen: open, exposed: dashboard.occlusionState.contains(.visible),
            panelShown: shown, expanded: model.expanded, recording: model.start != nil, interval: model.interval,
            menuStats: model.extraHistory || model.readouts.requiresSampling || rulesActive,
            hardware: detail || (shown && model.choice.needsHardware) || menu.contains(where: \.needsHardware)
                || (rulesActive && engine.needsHardware) || (open && model.rulePreviewNeedsHardware),
            sensors: detail || (shown && model.choice == .temperature) || menu.contains(.temperature)
                || (shown && model.adaptiveEnabled && model.signal == .hot),
            hints: model.hintEnabled && !sessionInactive && !screenLocked, background: model.prefs.background,
            statusOpen: statusWindow?.isVisible == true, backgroundResident: backgroundResident)
    }
    private func refreshShortcutMenu() {
        for item in trayMenu.items {
            guard let name = item.representedObject as? String, let action = QuickAction(rawValue: name) else { continue }
            let key = model.shortcuts.binding(for: action)
            if model.shortcuts.issue(for: action) != nil {
                item.title = action.title + "    快捷键未启用"
            } else {
                item.title = action.title + (key.map { "    " + $0.display } ?? "")
            }
        }
    }

    @objc private func runFromMenu(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let action = QuickAction(rawValue: name) else { return }
        performQuickAction(action)
    }

    @objc private func openPalette() { performQuickAction(.palette) }
    @objc private func openShortcuts() { performQuickAction(.shortcuts) }

    func performQuickAction(_ action: QuickAction) {
        guard !quitting, !suspended, !sessionInactive, !screenLocked, dashboard != nil,
              model.shortcuts.recording == nil else { return }
        if let modal = NSApp.modalWindow {
            modal.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard dashboard.attachedSheet == nil else { openDash(); return }
        if quickPanel.isVisible {
            quickPanel.dismiss()
            if action == .palette { return }
        }
        if action != .status { statusWindow?.dismiss() }
        switch action {
        case .palette:
            model.showRecord = false
            quickPanel.present(store: model.shortcuts) { [weak self] action in self?.performQuickAction(action) }
        case .status: toggleStatus()
        case .notch: toggleNotch()
        case .floating: toggleFloating()
        case .background: sendToBackground()
        case .dashboard: openDash()
        default:
            openDash()
            model.showDestination(action)
        }
    }

    @objc private func statusItemPressed() {
        guard let button = statusItem?.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || (event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true) {
            statusWindow?.dismiss()
            let position = NSPoint(x: button.bounds.minX, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
            trayMenu.popUp(positioning: nil, at: position, in: button)
            return
        }
        if event?.type == .leftMouseDown, event?.eventNumber == dismissedAtEvent { return }
        toggleStatus()
    }
    private func statusFrame() -> CGRect? {
        guard let button = statusItem?.button, let screen = button.window?.screen ?? dashboard.screen ?? mainDisplay else { return nil }
        let fallback = CGRect(x: screen.visibleFrame.maxX - 45, y: screen.visibleFrame.maxY, width: 20, height: 22)
        let anchor = button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        let actual = anchor.flatMap { screen.frame.intersects($0) ? $0 : nil } ?? fallback
        return StatusPlacement.frame(anchor: actual, visible: screen.visibleFrame, size: StatusFlyout.size)
    }
    @objc private func toggleStatus() {
        if let statusWindow {
            let visible = statusWindow.isVisible
            statusWindow.dismiss()
            if visible { return }
        }
        guard let button = statusItem?.button, let frame = statusFrame() else { return }
        let view = StatusWindow(frame: frame, model: model) { [weak self] action in self?.routeStatus(action) }
        view.dismissed = { [weak self] in
            self?.statusItem?.button?.highlight(false)
            let event = NSApp.currentEvent
            self?.dismissedAtEvent = event?.type == .leftMouseDown ? event?.eventNumber : nil
            self?.statusWindow = nil
        }
        statusWindow = view
        view.makeKeyAndOrderFront(nil)
        button.highlight(true)
    }
    private func routeStatus(_ action: StatusAction) {
        statusWindow?.dismiss()
        guard dashboard.attachedSheet == nil else { openDash(); return }
        switch action {
        case .open: openDash()
        case .metric(let metric):
            model.select(.overview)
            model.overviewDetail = metric
            openDash()
        case .toggleNotch: toggleNotch()
        case .toggleFloating: toggleFloating()
        case .settings: showSettings()
        case .record: showSession()
        }
    }
    private func updateMenu() {
        guard let tray = statusItem, let button = tray.button else { return }
        let summary = model.readouts.title(
            sample: model.latest, usage: model.usage.enabled ? model.usage.today : nil)
        let style = model.readouts.style
        let glyph = TrayGlyph(style, history: model.history)
        // The icon and the optional text change independently, including in icon-only mode.
        let changed = lastGlyph != glyph
        if changed {
            lastGlyph = glyph
            button.image = glyph.image()
        }
        if button.title != summary {
            button.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            button.imagePosition = summary.isEmpty ? .imageOnly : .imageLeading
            button.title = summary
            tray.length = summary.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
            if let panel = statusWindow, let frame = statusFrame(), frame.origin != panel.frame.origin {
                panel.setFrameOrigin(frame.origin)
            }
        } else if !changed { return }
        let info = summary.isEmpty ? style.explanation : summary
        let description = AppBrand.name + " · " + info + "\n" + trayHint
        if button.toolTip != description {
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
    }
    private func adjustUsage() {
        if suspended || sessionInactive || screenLocked { model.usage.suspend() } else { model.usage.resume() }
    }
    @objc private func leaveSession() {
        sessionInactive = true
        quickPanel.dismiss()
        runBanner.dismiss()
        automationBanner.dismiss()
        model.automation.engine.resetContinuity()
        clearHint()
        adjustUsage()
    }
    @objc private func returnSession() {
        sessionInactive = false
        showRunFinish()
        adjustUsage()
    }
    @objc private func lockScreen() {
        statusWindow?.dismiss()
        screenLocked = true
        quickPanel.dismiss()
        runBanner.dismiss()
        automationBanner.dismiss()
        model.automation.engine.resetContinuity()
        clearHint()
        adjustUsage()
    }
    @objc private func unlockScreen() {
        screenLocked = false
        showRunFinish()
        adjustUsage()
    }
    @objc private func showReadouts() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        model.settings(.readouts)
    }
    @objc private func showSettings() {
        openDash()
        if dashboard.attachedSheet == nil { model.settings() }
    }
    @objc private func zoomWorkspace() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        if model.canZoomWorkspace { model.toggleWorkspaceWide() }
        else { model.select(.tasks); model.setWorkspaceWide(true) }
    }
    private func resizeDashboard(_ wide: Bool) -> CGSize {
        guard let screen = dashboard.screen ?? mainDisplay else { return WorkspaceWindow.normal }
        if wide { compactFrame = dashboard.frame }
        let saved = compactFrame.flatMap { screen.visibleFrame.intersects($0) ? $0 : nil }
        let rect = WorkspaceWindow.frame(around: saved ?? dashboard.frame, in: screen.visibleFrame, expanded: wide)
        if !wide { compactFrame = nil }
        dashboard.setFrame(rect, display: true, animate: dashboard.isVisible && !model.reduce)
        return rect.size
    }
    private func showRunFinish() {
        guard !screenLocked, !sessionInactive, !suspended, let reason = deferredFinish else { return }
        deferredFinish = nil
        guard model.runFinished else { return }
        runBanner.present(reason) { [weak self] in
            guard let self, dashboard.attachedSheet == nil else { return }
            model.runFinished = false
            model.runHistoryVisible = true
            model.openTool(.run)
            openDash()
        }
    }
    @objc private func openRules() {
        guard dashboard.attachedSheet == nil else { return }
        model.openTool(.automation)
        openDash()
    }
    @objc private func openWriteTracker() {
        guard dashboard.attachedSheet == nil else { return }
        model.openTool(.writes)
        openDash()
    }
    private func evaluateRules(_ sample: MachineSample) {
        guard !quitting, !screenLocked, !sessionInactive, !suspended,
              model.automation.engine.needsSamples else { return }
        let events = model.automation.engine.accept(sample)
        guard let first = events.first else { return }
        let results = model.executeRules(events, canNavigate: dashboard.attachedSheet == nil && NSApp.modalWindow == nil)
        if results.contains(where: { $0.outcome == .opened }) { openDash() }
        let metric = first.rule.metric
        let detail = events.count == 1 ? metric.title + "  " + metric.text(first.value) : "\(events.count) 条规则同时触发"
        automationBanner.present(name: "自动化", detail: detail, symbol: metric.symbol, stacked: runBanner.visible) { [weak self] in
            guard let self, dashboard.attachedSheet == nil else { return }
            if model.automation.draft == nil { model.automation.historyVisible = true }
            openRules()
        }
    }
    @objc private func openPorts() {
        guard dashboard.attachedSheet == nil else { return }
        model.openTool(.ports)
        openDash()
    }
    @objc private func showHardware() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        model.hardwareMore = false
        model.select(.hardware)
    }
    @objc private func showUsage() {
        openDash()
        if dashboard.attachedSheet == nil { model.select(.usage) }
    }
    @objc private func openDay() {
        openDash()
        if dashboard.attachedSheet == nil { model.openInsights(.day) }
    }
    @objc private func openInsights() {
        openDash()
        if dashboard.attachedSheet == nil { model.openInsights() }
    }
    @objc private func showCharges() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        model.openCharges()
    }
    @objc private func showSnapshots() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        model.openSnapshots()
    }

    @objc private func openReplay() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        if model.canReview(from: Date().addingTimeInterval(-900), to: Date()) {
            model.reviewRecent()
        } else {
            model.select(.overview)
        }
    }
    @objc private func openComparison() {
        openDash()
        guard dashboard.attachedSheet == nil else { return }
        model.compareRecords()
    }
    private func clearHint() {
        hintReader = nil
        hintDate = nil
        lastHint = nil
    }
    private func activeHint(at date: Date) async -> LoadHint? {
        guard model.hintEnabled, !screenLocked, !sessionInactive, !Task.isCancelled else { return nil }
        if model.showingContent, !model.inspecting, model.feature == .tasks || model.feature == .xcode,
           let at = model.tasks.snapshotDate, (0...2.6).contains(date.timeIntervalSince(at)) {
            hintReader = nil
            lastHint = LoadHint.busiest(in: model.tasks.rows, at: at)
            hintDate = at
            return lastHint
        }
        let elapsed = hintDate.map { date.timeIntervalSince($0) } ?? .infinity
        if (0..<2.5).contains(elapsed) { return lastHint }
        if elapsed < 0 || elapsed > 7.5 { clearHint() }
        let reader = hintReader ?? ProcessReader()
        hintReader = reader
        let rows = try? await reader.read(developerInfo: false, maxGap: 7.5)
        guard reader === hintReader else { return nil }
        guard model.hintEnabled, !screenLocked, !sessionInactive, !Task.isCancelled else { return nil }
        lastHint = rows.flatMap { LoadHint.busiest(in: $0, at: date) }
        hintDate = date
        return lastHint
    }
    func startSampler() {
        sampling?.cancel()
        sampling = Task { [weak self] in
            guard let self else { return }
            await sampler.reset()
            model.usage.tick()
            var nextChargeRead = ContinuousClock.now
            while !Task.isCancelled && !suspended {
                let tickStart = ContinuousClock.now
                let policy = samplingPolicy
                let visible = policy.dashboardOpen && policy.exposed
                if model.windowVisible != visible { model.windowVisible = visible }
                if policy.cadence != nil {
                    var sample = await sampler.sample(
                        includeHardware: policy.hardware, includeSensors: policy.sensors)
                    if policy.hints { sample.loadHint = await activeHint(at: sample.date) } else { clearHint() }
                    if Task.isCancelled || suspended { return }
                    model.charges.observe(sample.powerDetails, at: sample.date)
                    model.awayWatch.power(external: sample.powerDetails.externalPower, at: sample.date)
                    nextChargeRead = tickStart.advanced(by: .seconds(24))
                    model.accept(sample)
                    evaluateRules(sample)
                } else {
                    clearHint()
                    await sampler.reset()
                    if model.charges.enabled && tickStart >= nextChargeRead {
                        readCharge()
                        nextChargeRead = tickStart.advanced(by: .seconds(24))
                    }
                }
                updateMenu()
                let seconds = policy.cadence ?? 3
                for elapsed in 1...seconds {
                    let due = tickStart.advanced(by: .seconds(elapsed))
                    do { try await Task.sleep(until: max(due, .now.advanced(by: .milliseconds(40))),
                                              tolerance: .milliseconds(18), clock: .continuous) } catch { return }
                    model.usage.tick()
                    if policy != samplingPolicy { break }
                    if elapsed < seconds && model.readouts.chosen.contains(where: \.isUsage) { updateMenu() }
                }
            }
        }
    }
    @objc func sleeping(_ notification: Notification) {
        quickPanel.dismiss()
        if notification.name == NSWorkspace.willSleepNotification {
            let now = Date()
            let reading = PowerReading.read(at: now)
            model.charges.observe(reading, at: now)
            model.awayWatch.power(external: reading.externalPower, at: now)
            model.restHistory.begin(at: now, power: reading,
                                    hint: model.hintEnabled ? model.latest?.loadHint : nil)
        }
        model.charges.pause(at: Date())
        model.dayLog.pause()
        statusWindow?.dismiss()
        automationBanner.dismiss()
        model.automation.engine.resetContinuity()
        suspended = true
        clearHint()
        adjustUsage()
        sampling?.cancel()
        model.windowVisible = false
    }
    @objc func woke(_ notification: Notification) {
        if notification.name == NSWorkspace.didWakeNotification {
            let now = Date()
            let reading = PowerReading.read(at: now)
            model.charges.observe(reading, at: now)
            model.awayWatch.power(external: reading.externalPower, at: now)
            model.restHistory.end(at: now, power: reading)
        }
        guard suspended else { return }
        suspended = false
        showRunFinish()
        adjustUsage()
        model.recorder.updateTime(Date())
        startSampler()
    }
    @objc func navigate(_ sender: NSMenuItem) {
        guard dashboard.attachedSheet == nil, let page = Feature(rawValue: sender.tag) else { return }
        model.select(page)
        openDash()
    }
    @objc func toggleFloating() { act(model.mode == .floating ? .hide : .detach) }
    @objc func showMemoryCleanup() {
        if dashboard.attachedSheet == nil { model.openMemoryCleanup() }
        openDash()
    }
    @objc func showSession() {
        openDash()
        model.showRecord = true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.scheme == "qifu-monitor" && $0.host == "session" }) else { return }
        if dashboard != nil { showSession() } else { model.showRecord = true }
    }
    @objc private func closeDashboard() {
        if quickPanel.isVisible { quickPanel.dismiss(); return }
        if let window = statusWindow, window.isVisible { window.dismiss(); return }
        if let sheet = dashboard.attachedSheet as? ClosePanel { sheet.cancelOperation(nil); return }
        guard dashboard.isVisible, !dashboard.isMiniaturized else { return }
        dashboard.performClose(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === dashboard else { return true }
        guard !quitting, sender.attachedSheet == nil, !backgroundResident else { return false }
        switch model.prefs.closeBehavior {
        case .ask:
            let sheet = ClosePanel(model: model)
            sender.beginSheet(sheet) { [weak self] result in
                guard result == .OK, let choice = sheet.decision else { return }
                // The sheet is still attached inside AppKit's completion handler.
                // Return to the main loop before changing the activation policy.
                DispatchQueue.main.async { [weak self, remember = sheet.remember] in
                    guard let self, !quitting else { return }
                    model.prefs.rememberClose(choice, remember: remember)
                    if choice == .background { sendToBackground() }
                    else if choice == .quit { NSApp.terminate(nil) }
                }
            }
        case .background: sendToBackground()
        case .quit: NSApp.terminate(nil)
        }
        return false
    }

    func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
        guard sheet is ClosePanel else { return rect }
        var position = rect
        position.origin.y = ((window.contentLayoutRect.height + sheet.frame.height) / 2).rounded()
        return position
    }

    @objc private func sendToBackground() {
        guard !quitting, !backgroundResident, dashboard.attachedSheet == nil else { return }
        model.shortcuts.stopRecording()
        quickPanel.dismiss()
        backgroundResident = true
        trayBackground.isHidden = true
        statusWindow?.dismiss()
        model.windowVisible = false
        dashboard.orderOut(nil)
        // Only hide the dashboard. The menu item and independent panels stay usable.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTestHost { return .terminateNow }
        if quitting { return .terminateLater }
        quitting = true
        model.shortcuts.shutdown()
        quickPanel.dismiss()
        sampling?.cancel()
        let memoryJob = model.memoryCleaner.cancelForExit()
        statusWindow?.dismiss()
        pending?.cancel()
        settle?.cancel()
        model.dayLog.pause(exiting: true)
        automationBanner.dismiss()
        model.writeTracker.stop()
        model.runWatch.stop()
        model.awayWatch.stop()
        runBanner.dismiss()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        model.charges.pause(at: Date())
        model.usage.suspend()
        model.fans.shutdown()
        model.cleanup.cancel()
        let moleJob = model.cleanup.mole.cancelForExit()
        if model.start == nil && !model.recorder.isEnding && memoryJob == nil && moleJob == nil { return .terminateNow }
        Task {
            await model.recorder.finishForExit()
            await memoryJob?.value
            await moleJob?.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    @objc func toggleNotch() { act(model.mode == .top ? .hide : .attach) }
    @objc func openDash() {
        guard !quitting, dashboard != nil else { return }
        quickPanel.dismiss()
        if backgroundResident {
            backgroundResident = false
            trayBackground.isHidden = false
            NSApp.setActivationPolicy(.regular)
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if dashboard.isMiniaturized { dashboard.deminiaturize(nil) }
        dashboard.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        // XCTest runs this delegate without a dashboard. A Dock reopen may still reach the test host.
        guard !isTestHost else { return false }
        #endif
        openDash()
        return true
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard panel != nil else { return }
        statusWindow?.dismiss()
        if model.workspaceWide { model.setWorkspaceWide(false) }
        if model.mode == .top {
            act(.attach)
        } else if model.mode == .floating
            && !NSScreen.screens.contains(where: { $0.visibleFrame.contains(panel.frame) })
        {
            act(.detach)
        }
    }
    func topFrame(_ large: Bool) -> CGRect {
        guard let s = mainDisplay else { return .zero }
        if let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea,
            s.safeAreaInsets.top > 0, right.minX > left.maxX
        {
            model.cutoutWidth = right.minX - left.maxX
            model.cutoutHeight = s.safeAreaInsets.top
            let cx = (left.maxX + right.minX) / 2
            let w = large ? model.openedWidth : model.closedWidth
            let h = large ? model.openedHeight : model.closedHeight
            return CGRect(x: cx - w / 2, y: s.frame.maxY - h, width: w, height: h)
        }
        model.cutoutHeight = 0
        model.cutoutWidth = 0
        let w = large ? bigSize.width : model.topWidth
        let h = large ? bigSize.height : stripHeight
        return CGRect(x: s.visibleFrame.midX - w / 2, y: s.visibleFrame.maxY - h, width: w, height: h)
    }
    func level(_ rests: Bool) {
        panel.restsOnBezel = rests
        panel.collectionBehavior =
            rests
            ? [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            : [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        panel.level = rests ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : (model.mode == .top || model.prefs.alwaysOnTop ? .floating : .normal)
        panel.hasShadow = !rests
    }
    func move(_ rect: CGRect) {
        panel.setFrame(rect, display: true)
        panel.invalidateShadow()
    }
    func act(_ intent: Intent) {
        if case .status = intent { toggleStatus(); return }
        if case .replay = intent {
            openReplay()
            return
        }
        if case .rhythm = intent {
            showUsage()
            if dashboard.attachedSheet == nil && model.usage.enabled { model.rhythmLink = UUID() }
            return
        }
        if case .open = intent {
            model.select(.overview)
            openDash()
            return
        }
        pending?.cancel()
        settle?.cancel()
        switch intent {
        case .open, .status, .replay, .rhythm: break
        case .hide:
            model.mode = .hidden
            panel.orderOut(nil)
        case .attach:
            model.mode = .top
            model.expanded = false
            locked = false
            let frame = topFrame(false)
            level(model.wrapped)
            move(frame)
            panel.orderFrontRegardless()
        case .detach:
            model.mode = .floating
            level(false)
            model.expanded = true
            let v = (dashboard.screen ?? mainDisplay)?.visibleFrame ?? dashboard.frame
            if let point = floatingPoint,
                NSScreen.screens.contains(where: { $0.visibleFrame.contains(.init(origin: point, size: bigSize)) })
            {
                move(.init(origin: point, size: bigSize))
            } else {
                move(
                    .init(
                        x: v.maxX - bigSize.width - 24, y: v.maxY - bigSize.height - 50, width: bigSize.width,
                        height: bigSize.height))
            }
            panel.orderFrontRegardless()
        case .expand:
            guard model.mode == .top else { return }
            move(topFrame(true))
            withAnimation(model.reduce ? nil : .spring(duration: 0.30, bounce: 0.10)) { model.expanded = true }
        case .collapse:
            guard model.mode == .top else { return }
            locked = hovered
            withAnimation(model.reduce ? nil : .easeOut(duration: 0.16)) { model.expanded = false }
            settle = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(self?.model.reduce == true ? 0 : 175))
                guard let self, !Task.isCancelled, self.model.mode == .top, !self.model.expanded else { return }
                self.move(self.topFrame(false))
                self.locked = false
            }
        }
        UserDefaults.standard.set(model.mode.rawValue, forKey: "panelMode")
    }
    func hover(_ inside: Bool) {
        hovered = inside
        pending?.cancel()
        if !inside { locked = false }
        if inside && !model.hoverEnabled { return }
        guard model.mode == .top, origin == nil, !locked, inside != model.expanded else { return }
        let delay = inside ? model.prefs.hoverDelay : model.prefs.closeDelay
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !Task.isCancelled, self.model.mode == .top, self.hovered == inside else { return }
            self.act(inside ? .expand : .collapse)
        }
    }
    func drag(_ a: NSPoint, _ b: NSPoint, _ done: Bool) {
        let dx = b.x - a.x
        let dy = b.y - a.y
        if origin == nil && hypot(dx, dy) < 4 { return }
        if origin == nil {
            origin = NSPoint(x: panel.frame.midX - bigSize.width / 2, y: panel.frame.minY)
            pending?.cancel()
            settle?.cancel()
            withAnimation(model.reduce ? nil : .easeOut(duration: 0.16)) {
                model.mode = .floating
                model.expanded = true
            }
            level(false)
            move(.init(origin: origin!, size: bigSize))
        }
        guard let o = origin,
            let v = (NSScreen.screens.first(where: { $0.frame.contains(b) }) ?? mainDisplay)?.visibleFrame
        else { return }
        let p = NSPoint(
            x: max(v.minX, min(o.x + dx, v.maxX - bigSize.width)),
            y: max(v.minY, min(o.y + dy, v.maxY - bigSize.height)))
        panel.setFrameOrigin(p)
        if done {
            floatingPoint = p
            UserDefaults.standard.set(NSStringFromPoint(p), forKey: "floatingPoint")
            UserDefaults.standard.set(DockMode.floating.rawValue, forKey: "panelMode")
            origin = nil
            let dock = topFrame(true)
            if abs(panel.frame.midX - dock.midX) < 85 && abs(panel.frame.maxY - min(v.maxY, dock.maxY)) < 20
                && mainDisplay?.frame.contains(b) == true
            {
                act(.attach)
            }
        }
    }
}
@main struct Entry {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = ApplicationController()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
