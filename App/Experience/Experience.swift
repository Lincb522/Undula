import AppKit
import SwiftUI

enum PreferencePane: String, CaseIterable, Identifiable {
    case general = "启动与动效"
    case monitor = "采样与记录"
    case panel = "刘海与悬浮窗"
    case readouts = "菜单栏图标"
    case shortcuts = "快捷键"
    case tasks = "任务管理"
    case privacy = "数据与隐私"
    case permissions = "权限与访问"
    case developer = "开发者"
    var id: Self { self }
    var icon: String {
        switch self {
        case .general: "sparkles.rectangle.stack"
        case .monitor: "waveform.path"
        case .panel: "macbook"
        case .readouts: "menubar.rectangle"
        case .shortcuts: "keyboard"
        case .tasks: "list.bullet.indent"
        case .privacy: "hand.raised"
        case .permissions: "lock.shield"
        case .developer: "person.crop.square"
        }
    }
}

@MainActor @Observable final class ExperiencePreferences {
    private let store: UserDefaults
    var ruler: Bool { didSet { store.set(ruler, forKey: "overview.ruler") } }
    var launchMotion: Bool { didSet { store.set(launchMotion, forKey: "startup.motion") } }
    var guideSeen: Bool { didSet { store.set(guideSeen, forKey: "welcome.seen.v1") } }
    var startPage: Feature { didSet { store.set(startPage.rawValue, forKey: "startup.feature") } }
    var closeBehavior: CloseBehavior { didSet { store.set(closeBehavior.rawValue, forKey: "window.closeBehavior") } }
    var background: Int { didSet { store.set(background, forKey: "sampling.background") } }
    var recordMinutes: Int { didSet { store.set(recordMinutes, forKey: "session.minutes") } }
    var historyMinutes: Int { didSet { store.set(historyMinutes, forKey: "overview.minutes") } }
    var hoverDelay: Int { didSet { store.set(hoverDelay, forKey: "notch.openDelay") } }
    var closeDelay: Int { didSet { store.set(closeDelay, forKey: "notch.closeDelay") } }
    var alwaysOnTop: Bool { didSet { store.set(alwaysOnTop, forKey: "floating.above") } }
    var taskTree: Bool { didSet { store.set(taskTree, forKey: "tasks.tree") } }
    var compactTasks: Bool { didSet { store.set(compactTasks, forKey: "tasks.dense") } }
    var taskFocus: Bool { didSet { store.set(taskFocus, forKey: "tasks.focus") } }

    init(_ defaults: UserDefaults = .standard) {
        store = defaults
        func number(_ key: String, _ allowed: [Int], _ fallback: Int) -> Int {
            let n = defaults.integer(forKey: key)
            return allowed.contains(n) ? n : fallback
        }
        ruler = defaults.object(forKey: "overview.ruler") as? Bool ?? true
        launchMotion = defaults.object(forKey: "startup.motion") as? Bool ?? true
        guideSeen = defaults.bool(forKey: "welcome.seen.v1")
        startPage = Feature(rawValue: defaults.integer(forKey: "startup.feature")) ?? .overview
        closeBehavior = CloseBehavior(rawValue: defaults.string(forKey: "window.closeBehavior") ?? "") ?? .ask
        background = number("sampling.background", [3, 4, 5], 3)
        recordMinutes = number("session.minutes", [5, 15, 30, 60], 15)
        historyMinutes = number("overview.minutes", [1, 5, 15], 1)
        hoverDelay = number("notch.openDelay", [70, 165, 350], 165)
        closeDelay = number("notch.closeDelay", [180, 340, 800], 340)
        alwaysOnTop = defaults.object(forKey: "floating.above") as? Bool ?? true
        taskTree = defaults.object(forKey: "tasks.tree") as? Bool ?? true
        compactTasks = defaults.bool(forKey: "tasks.dense")
        taskFocus = defaults.bool(forKey: "tasks.focus")
    }
}

enum WorkspaceWindow {
    static let normal = CGSize(width: mainWidth, height: mainHeight)
    static func frame(around rect: CGRect, in screen: CGRect, expanded: Bool) -> CGRect {
        let size = expanded
            ? CGSize(width: max(mainWidth, min(1300, screen.width - 40)),
                     height: max(mainHeight, min(850, screen.height - 40)))
            : normal
        let x = max(screen.minX, min(screen.maxX - size.width, (rect.midX - size.width / 2).rounded()))
        let y = max(screen.minY, min(screen.maxY - size.height, (rect.midY - size.height / 2).rounded()))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

extension Monitor {
    var showingContent: Bool { presentation == .page }
    var canZoomWorkspace: Bool {
        (feature == .tasks || feature == .cleanup) && !inspecting && showingContent
    }
    var canZoomTasks: Bool { feature == .tasks && canZoomWorkspace }

    func setWorkspaceWide(_ wide: Bool) {
        guard wide != workspaceWide, !wide || canZoomWorkspace else { return }
        workspaceWide = wide
        canvasSize = resizeDashboard(wide)
    }
    func toggleWorkspaceWide() { setWorkspaceWide(!workspaceWide) }

    func beginExperience() {
        feature = prefs.startPage
        span = prefs.historyMinutes * 60
        presentation = prefs.guideSeen ? .page : .guide
        if prefs.launchMotion { playSignature() }
        if prefs.taskFocus && canZoomTasks { setWorkspaceWide(true) }
    }
    func playSignature() {
        if !reduce { signatureID = UUID() }
    }
    func leaveWorkspace() {
        overviewCursor.release()
        overviewDetail = nil
        signatureID = nil
        replayingGuide = false
        setWorkspaceWide(false)
    }
    func settings(_ pane: PreferencePane? = nil) {
        leaveWorkspace()
        showRecord = false
        if let pane { preferencePane = pane }
        withAnimation(reduce ? nil : .snappy(duration: 0.28)) { presentation = .settings }
    }
    func closeSettings() {
        withAnimation(reduce ? nil : .snappy(duration: 0.24)) { presentation = .page }
        if prefs.taskFocus && canZoomTasks { setWorkspaceWide(true) }
    }
    func replayGuide() {
        leaveWorkspace()
        replayingGuide = true
        withAnimation(reduce ? nil : .smooth(duration: 0.3)) { presentation = .guide }
    }
    func finishGuide() {
        prefs.guideSeen = true
        withAnimation(reduce ? nil : .smooth(duration: 0.32)) {
            presentation = replayingGuide ? .settings : .page
            replayingGuide = false
        }
        if prefs.taskFocus && canZoomTasks { setWorkspaceWide(true) }
    }
}
