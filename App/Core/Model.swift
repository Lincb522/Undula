import AppKit
import Observation
import SwiftUI

enum AppBrand {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Undula"
}

extension Color {
    static let focus = Color.sunny
}

enum Feature: Int, CaseIterable, Identifiable {
    case overview, power, tasks, xcode, cleanup, fans, hardware, usage, tools
    var id: Int { rawValue }
    var title: String { ["概览", "耗电", "任务管理", "Xcode", "清理", "风扇", "硬件", "键鼠", "工具"][id] }
    var symbol: String {
        ["waveform.path.ecg", "bolt", "list.bullet.rectangle", "hammer", "sparkles", "fan", "cpu", "keyboard", "square.grid.2x2"][id]
    }
}

enum Metric: Int, CaseIterable, Identifiable {
    case cpu, ram, net, power, disk, gpu, read, write, upload, temperature, watts
    var id: Int { rawValue }
    var short: String { ["CPU", "内存", "下载", "电量", "可用", "GPU", "读取", "写入", "上传", "温度", "功率"][id] }
    var title: String {
        ["CPU 占用率", "已用内存", "网络下载", "电池电量", "磁盘可用", "GPU 占用率", "磁盘读取", "磁盘写入", "网络上传", "CPU 热区均温", "整机功率估算"][id]
    }
    var symbol: String {
        [
            "cpu", "memorychip", "arrow.down", "battery.75percent", "internaldrive", "square.grid.3x3",
            "arrow.down.to.line", "arrow.up.to.line", "arrow.up", "thermometer.medium", "bolt",
        ][id]
    }
    var unit: String { ["%", "GB", "MB/s", "%", "GB", "%", "MB/s", "MB/s", "MB/s", "°C", "W"][id] }
    var rate: Bool { [.net, .upload, .read, .write].contains(self) }
    var needsHardware: Bool { [.gpu, .read, .write].contains(self) }
    func string(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        let decimal = (self == .ram || rate || self == .disk || self == .watts) && v < 100
        return String(format: decimal ? "%.1f" : "%.0f", v)
    }
    func value(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        if rate && v < 1 { return String(format: "%.0f KB/s", v * 1000) }
        return string(v) + (unit == "%" ? "" : " ") + unit
    }
    func reading(_ sample: MachineSample?) -> Double? {
        guard let sample else { return nil }
        switch self {
        case .cpu: return sample.cpu
        case .ram: return sample.memoryGB
        case .net: return sample.downMB
        case .power: return sample.battery
        case .disk: return sample.availableDiskGB
        case .gpu: return sample.hardware.gpuPercent
        case .read: return sample.hardware.readMB
        case .write: return sample.hardware.writeMB
        case .upload: return sample.upMB
        case .temperature: return sample.sensors.cpuMean
        case .watts: return sample.systemWatts
        }
    }
    func detail(_ sample: MachineSample?) -> String {
        guard let sample else { return "正在采样" }
        switch self {
        case .cpu:
            guard let cpu = sample.cpu, let sys = sample.systemCPU else { return "等待下一次采样" }
            return
                "用户  \(value(max(0,cpu.rounded(.toNearestOrEven)-sys.rounded(.toNearestOrEven))))    系统  \(value(sys))"
        case .ram: return "共 \(Int(sample.totalGB.rounded())) GB    压力\(sample.pressure)"
        case .net: return "\(sample.networkName)    上传 \(value(sample.upMB))"
        case .power: return sample.powerState
        case .disk: return "启动磁盘"
        case .gpu: return sample.hardware.gpuName ?? "图形处理器"
        case .read: return "内置磁盘    写入 " + value(sample.hardware.writeMB)
        case .write: return "内置磁盘    读取 " + value(sample.hardware.readMB)
        case .upload: return sample.networkName + "    下载 " + value(sample.downMB)
        case .temperature: return "热区最高 " + value(sample.sensors.cpu.max().map(Double.init))
        case .watts: return sample.powerState
        }
    }
}

struct Series {
    let metric: Metric
    let span: TimeInterval
    let end: Date
    let entries: [MachineSample]
    let mean: Double?
    let maximum: Double?
    let ceiling: Double
    init(_ m: Metric, history: [MachineSample], limit: Int) {
        metric = m
        let latest = history.last?.date ?? Date()
        end = latest
        let start = latest.addingTimeInterval(-Double(limit))
        let recent = history.reversed().prefix(while: { $0.date >= start }).reversed()
        entries = Array(recent)
        span = min(
            Double(limit),
            max(min(10, Double(limit)), latest.timeIntervalSince(recent.first?.date ?? latest).rounded(.up)))
        let readings = recent.compactMap { m.reading($0) }
        mean = readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
        let peak = readings.max()
        maximum = peak
        switch m {
        case .cpu, .power, .gpu: ceiling = 100
        case .ram: ceiling = max(1, history.last?.totalGB ?? 1)
        case .net, .upload, .read, .write, .watts: ceiling = max(0.02, (peak ?? 0) * 1.16)
        case .disk, .temperature: ceiling = max(1, (peak ?? 0) * 1.15)
        }
    }
    func fraction(_ entry: MachineSample) -> CGFloat {
        max(0, min(1, 1 - entry.date.distance(to: end) / span))
    }
    func nearest(_ x: CGFloat) -> MachineSample? {
        let date = end.addingTimeInterval(-span * (1 - x))
        guard let first = entries.first, date >= first.date, date <= end else { return nil }
        let point = entries.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        if let point, abs(point.date.timeIntervalSince(date)) < 5.5, metric.reading(point) != nil { return point }
        return nil
    }
}

enum DockMode: String { case top, floating, hidden }
enum Intent { case open, status, replay, rhythm, attach, detach, hide, expand, collapse }

@MainActor @Observable final class Monitor {
    let shortcuts = ShortcutStore()
    var feature: Feature = .overview
    var choice: Metric = Metric(rawValue: UserDefaults.standard.integer(forKey: "metric")) ?? .cpu
    var span = 60
    let overviewCursor = OverviewCursor()
    var overviewDetail: Metric?
    var mode = DockMode.top
    var expanded = false
    var cutoutWidth: CGFloat = 0
    var cutoutHeight: CGFloat = 0
    var topWidth: CGFloat = 185
    var interval = [1, 2, 5].first(where: { $0 == UserDefaults.standard.integer(forKey: "interval") }) ?? 1 {
        didSet { UserDefaults.standard.set(interval, forKey: "interval") }
    }
    var liveEnabled = UserDefaults.standard.object(forKey: "liveEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(liveEnabled, forKey: "liveEnabled") }
    }
    var showRecord = false
    var hoverEnabled = UserDefaults.standard.object(forKey: "hoverEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hoverEnabled, forKey: "hoverEnabled") }
    }
    var windowVisible = true
    // Keep a single observable destination. Clearing one overlay before enabling
    // the next can make a SwiftUI transition render the intervening dashboard.
    enum Presentation { case page, settings, insights, guide }
    var presentation: Presentation = .page
    var showOptions: Bool { presentation == .settings }
    var showInsights: Bool { presentation == .insights }
    var guideVisible: Bool { presentation == .guide }
    var restHistory = RestHistory()
    let snapshots = ProcessSnapshots()
    var snapshotsPaused = false
    let dayLog = DayLog()
    var dayRange: ClosedRange<Date>?
    var dayOrigin: InsightTab?
    var dayFocus: Date?
    var insightTab: InsightTab = .engine
    var showRest = false
    var selectedBuildID: URL?
    var selectedDischarge: Date?
    var buildAtCursor: Date?
    func openDay(range: ClosedRange<Date>, focus: Date? = nil) {
        let source = showInsights ? insightTab : nil
        openInsights(.day)
        dayRange = range
        dayFocus = focus
        dayOrigin = source
    }
    func openSnapshots() {
        openInsights(.snapshots)
    }

    func openInsights(_ section: InsightTab = .engine) {
        dayRange = nil
        dayFocus = nil
        dayOrigin = nil
        insightTab = section
        leaveWorkspace()
        showRecord = false
        withAnimation(reduce ? nil : .snappy(duration: 0.23)) { presentation = .insights }
    }
    let prefs: ExperiencePreferences
    var replayingGuide = false
    var signatureID: UUID?
    var preferencePane = PreferencePane.general
    var workspaceWide = false
    var canvasSize = WorkspaceWindow.normal
    @ObservationIgnored var resizeDashboard: (Bool) -> CGSize = { _ in WorkspaceWindow.normal }
    @ObservationIgnored var changePanelLevel: () -> Void = {}

    init(preferences: ExperiencePreferences? = nil) {
        prefs = preferences ?? ExperiencePreferences()
    }
    var hardwareMore = false
    var clip: ReviewClip?
    var comparing = false
    var comparisonID = UUID()
    var quickPair: [PerformanceRecord]?
    @ObservationIgnored var discardHint: () -> Void = {}
    var rhythmLink: UUID?
    @ObservationIgnored private var tracker = SignalTracker()
    private(set) var signal: LoadSignal?
    var adaptiveEnabled = UserDefaults.standard.bool(forKey: "pulse.adaptive") {
        didSet { UserDefaults.standard.set(adaptiveEnabled, forKey: "pulse.adaptive") }
    }
    var hintEnabled = UserDefaults.standard.bool(forKey: "pulse.hints") {
        didSet {
            UserDefaults.standard.set(hintEnabled, forKey: "pulse.hints")
            if !hintEnabled {
                discardHint()
                restHistory.forgetNames()
                history = history.map { sample in
                    var copy = sample
                    copy.loadHint = nil
                    return copy
                }
                clip = nil
                quickPair = nil
            }
        }
    }
    var extraHistory = UserDefaults.standard.bool(forKey: "pulse.full") {
        didSet { UserDefaults.standard.set(extraHistory, forKey: "pulse.full") }
    }
    var panelMetric: Metric {
        guard adaptiveEnabled, let signal else { return choice }
        return signal.metric(for: latest)
    }
    let readouts = MenuReadouts()
    let charges = ChargeJournal()
    var chargesVisible = false
    func openCharges() {
        select(.power)
        chargesVisible = true
    }
    let usage = UsageStore()
    var history = [MachineSample]()
    var latest: MachineSample? { history.last }
    var metrics: [Metric] { [.cpu, .ram, .net, latest?.hasBattery == false ? .disk : .power] }
    var panelMetrics: [Metric] {
        let choice = panelMetric
        if metrics.contains(choice) { return metrics.filter { $0 != choice } }
        return [.cpu, .ram, choice == .upload ? .net : (latest?.hasBattery == false ? .net : .power)]
    }
    var action: (Intent) -> Void = { _ in }
    var drag: (NSPoint, NSPoint, Bool) -> Void = { _, _, _ in }
    var hover: (Bool) -> Void = { _ in }
    var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    let recorder = Recorder()
    let tasks = TaskCenter()
    let automation = AutomationDesk()
    let writeTracker = WriteTracker()
    let runWatch = RunWatch()
    let awayWatch = AwayWatch()
    var toolTab: ToolTab = .ports
    var locatedTask: RunningID?
    var runTarget: WatchedProcess?
    var runSelectionLost = false
    var runFinished = false
    var runHistoryVisible = false
    var runMinutes = 120
    var runAwake = false
    let fans = FanCenter()
    let cleanup = CleaningStore()
    let memoryCleaner = MemoryCleaner()
    var cleanupMode: CleanupMode = .memory
    func openMemoryCleanup() {
        cleanupMode = .memory
        select(.cleanup)
    }
    var start: Date? { recorder.active?.start }
    var remaining: String { recorder.remaining }
    func current(_ m: Metric) -> Double? { m.reading(latest) }
    func series(_ limit: Int) -> Series { Series(panelMetric, history: history, limit: limit) }
    func choose(_ m: Metric) {
        guard m != .power || latest?.hasBattery != false else { return }
        withAnimation(reduce ? nil : .snappy(duration: 0.23)) { choice = m }
        UserDefaults.standard.set(m.rawValue, forKey: "metric")
    }
    func select(_ page: Feature, locating target: RunningID? = nil) {
        if page == feature && canZoomWorkspace { return }
        locatedTask = target
        leaveWorkspace()
        withAnimation(reduce ? nil : .smooth(duration: 0.22)) {
            presentation = .page
            clip = nil
            comparing = false
            rhythmLink = nil
            quickPair = nil
            chargesVisible = false
            feature = page
        }
        if page == .tasks && prefs.taskFocus { setWorkspaceWide(true) }
    }
    func accept(_ sample: MachineSample) {
        if let latest, sample.date < latest.date { history.removeAll(keepingCapacity: true) }
        tracker.accept(sample)
        dayLog.add(DayPoint(sample, signal: tracker.current))
        if signal != tracker.current { signal = tracker.current }
        history.append(sample)
        let cutoff = sample.date.addingTimeInterval(-900)
        // Retain the single preceding reading for the power graph's left boundary.
        if let i = history.firstIndex(where: { $0.date >= cutoff }), i > 1 { history.removeFirst(i - 1) }
        if choice == .power && !sample.hasBattery { choice = .disk }
        recorder.ingest(sample)
    }
}
