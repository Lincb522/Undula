import AppKit
import Darwin
import Observation

@MainActor @Observable final class FanCenter {
    private(set) var probe = FanProbe.reading
    private(set) var thermal = ProcessInfo.processInfo.thermalState
    private(set) var issue: FanBridge.Issue?
    private(set) var note: String?
    private(set) var isActive = false
    private(set) var expires: Date?
    private(set) var managingService = false
    private(set) var serviceMessage: String?
    private(set) var restoring = false
    private(set) var limits: ClosedRange<Int>?
    var duration: FanDuration = .continuous
    var target = 0

    private(set) var confirmedAt: Date?
    private(set) var recoveryUnconfirmed = false
    private var lastCheck: ContinuousClock.Instant?
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var sampling = false
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var pulses: Task<Void, Never>?
    @ObservationIgnored private var sleepToken: NSObjectProtocol?
    @ObservationIgnored private var guardProcess: Process?
    @ObservationIgnored private var pulseFD: Int32 = -1
    @ObservationIgnored private let queue = DispatchQueue(label: "local.qifu.fans", qos: .utility)
    @ObservationIgnored private var lastFloors = [Int]()
    @ObservationIgnored private var releaseDeadline: Date?

    init() {
        sleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restore() }
        }
    }

    var ready: Bool {
        visible && !stopped && !restoring && !recoveryUnconfirmed && !isActive && !managingService
            && issue == nil && thermal == .nominal
            && lastCheck.map { ContinuousClock.now - $0 < .seconds(5) } == true
            && limits?.contains(target) == true && probe.selectable?.contains(target) == true
    }

    // Service management and hardware commands are mutually exclusive. Any in-flight
    // preflight is invalidated twice, including when the authorization panel is cancelled.
    func manageService(_ operation: @escaping @Sendable () async -> String?) {
        guard visible, !stopped, !managingService, !restoring, !isActive, !recoveryUnconfirmed,
              probe.automatic, !FanBridge.otherAppOpen else { return }
        managingService = true
        sessionID = UUID()
        lastCheck = nil
        serviceMessage = nil
        note = nil
        Task { [weak self] in
            let message = await operation()
            guard let self else { return }
            self.managingService = false
            self.sessionID = UUID()
            self.lastCheck = nil
            self.serviceMessage = message
            if !self.stopped { self.refresh() }
        }
    }

    func show(_ showing: Bool) {
        visible = showing
        if showing {
            refresh()
        } else {
            lastCheck = nil
            lastFloors.removeAll()
        }
        schedule()
    }

    private func schedule() {
        observer?.cancel()
        guard !stopped, visible || isActive || restoring else { return }
        observer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        guard !stopped, !sampling, !managingService else { return }
        thermal = ProcessInfo.processInfo.thermalState
        if thermal != .nominal { restore() }
        sampling = true
        let started = ContinuousClock.now
        let generation = sessionID
        let preflight = !isActive && !restoring && !managingService
        let bundle = Bundle.main.bundleURL
        queue.async { [weak self] in
            let sample = FanSensor.read()
            var problem: FanBridge.Issue?
            var state: FanBridge.State?
            do {
                try FanBridge.validateInstallation()
                state = try FanBridge.state()
                if FanBridge.otherAppOpen {
                    problem = .menu
                } else if state?.safetySuspended == true {
                    problem = .thermal
                } else if preflight && state?.idle == true && sample.selectable != nil {
                    if Self.helper(in: bundle) == nil { throw FanBridge.Issue.helper }
                    try FanBridge.checkTemperature()
                }
            } catch {
                problem = (error as? FanBridge.Issue) ?? .offline
            }
            let check = (state, problem)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sampling = false
                guard !self.stopped else { return }
                // Never publish an in-flight preflight as confirmation of a later release.
                guard self.sessionID == generation else {
                    self.refresh()
                    return
                }
                self.confirmedAt = Date()
                self.lastCheck = preflight && self.visible && check.1 == nil ? started : nil
                self.update(sample, state: check.0, problem: check.1)
            }
        }
    }

    private func update(_ sample: FanProbe, state: FanBridge.State?, problem: FanBridge.Issue?) {
        probe = sample
        issue = problem
        if restoring || recoveryUnconfirmed {
            if guardProcess == nil && state?.idle == true && sample.automatic {
                recoveryUnconfirmed = false
                restoring = false
                releaseDeadline = nil
                note = "已恢复系统自动"
                schedule()
                if visible && lastCheck == nil { refresh() }
            } else if let releaseDeadline, releaseDeadline < Date(), guardProcess == nil {
                restoring = false
                self.releaseDeadline = nil
                recoveryUnconfirmed = true
                note = "未确认自动模式，请检查 MacFanPro 后台服务。"
                schedule()
            }
        }
        if isActive {
            if !restoring {
                if problem != nil || state?.safetySuspended == true {
                    restore()
                } else if state?.owns(target) == true && sample.tracking(target) {
                    note = "已锁定 \(target) RPM"
                } else {
                    note = "等待目标和实际转速回读"
                }
            }
            return
        }
        if issue == nil && state?.idle != true { issue = .occupied }
        if let range = sample.selectable {
            lastFloors = Array((lastFloors + [range.lowerBound]).suffix(3))
            let floor = lastFloors.max() ?? range.lowerBound
            limits = floor <= range.upperBound ? floor...range.upperBound : nil
            // Start at the first whole 100 RPM mark above the conservative floor.
            if target == 0 { target = min(range.upperBound, ((floor + 99) / 100) * 100) }
            if let limits { target = min(limits.upperBound, max(limits.lowerBound, target)) }
        } else {
            limits = nil
        }
    }

    func lock(rpm: Int, minutes: FanDuration) {
        guard ready, rpm == target, duration == minutes,
            ProcessInfo.processInfo.thermalState == .nominal else {
            note = "风扇读数已变化，请重新确认。"
            return
        }
        guard let session = startChild(bundle: Bundle.main.bundleURL, rpm: rpm, minutes: minutes) else {
            note = "无法启动 \(AppBrand.name) 的风扇监护进程，未锁定。"
            return
        }
        guardProcess = session
        sessionID = UUID()
        lastCheck = nil
        isActive = true
        serviceMessage = nil
        expires = minutes == .continuous ? nil : Date().addingTimeInterval(TimeInterval(minutes.rawValue * 60))
        note = "正在核对风扇和温度"
        pulses = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.pulse() == true else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    nonisolated private static func helper(in bundle: URL) -> URL? {
        // The containing volume can be mounted via an alias. Never follow a link
        // inside the package when looking up the embedded monitor.
        let executable = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/QifuFanGuard")
        guard executable.resolvingSymlinksInPath().path == executable.path,
            FileManager.default.isExecutableFile(atPath: executable.path)
        else { return nil }
        return executable
    }

    private func startChild(bundle: URL, rpm: Int, minutes: FanDuration) -> Process? {
        guard let executable = Self.helper(in: bundle) else { return nil }
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return nil }
        let input = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        defer { try? input.close() }
        var yes: Int32 = 1
        guard setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0,
            fcntl(pair[0], F_SETFD, FD_CLOEXEC) == 0
        else {
            close(pair[0])
            return nil
        }
        let child = Process()
        child.executableURL = executable
        child.arguments = [String(rpm), String(minutes.rawValue), String(getpid())]
        child.standardInput = input
        child.standardError = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.terminationHandler = { [weak self] process in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.guardProcess === process else { return }
                self.finished(process.terminationReason == .exit ? process.terminationStatus : 17)
            }
        }
        do { try child.run() } catch {
            close(pair[0])
            return nil
        }
        pulseFD = pair[0]
        return child
    }

    private func pulse() -> Bool {
        guard pulseFD >= 0, isActive else { return false }
        var beat: UInt8 = 1
        guard expires.map({ Date() < $0 }) ?? true, ProcessInfo.processInfo.thermalState == .nominal,
            Darwin.send(pulseFD, &beat, 1, MSG_DONTWAIT) == 1
        else {
            restore()
            return false
        }
        return true
    }

    private func disconnect() {
        pulses?.cancel()
        pulses = nil
        if pulseFD >= 0 {
            Darwin.shutdown(pulseFD, SHUT_RDWR)
            close(pulseFD)
            pulseFD = -1
        }
    }

    func restore() {
        guard isActive, !restoring else { return }
        restoring = true
        note = "正在交回系统控制"
        disconnect()
    }

    private func finished(_ code: Int32) {
        disconnect()
        guardProcess = nil
        sessionID = UUID()
        isActive = false
        expires = nil
        lastFloors.removeAll()
        switch code {
        case 0, 17:
            restoring = true
            releaseDeadline = Date().addingTimeInterval(24)
            note = "正在核对自动模式"
        default:
            restoring = false
            switch code {
            case 10, 11: note = "未接管风扇，请检查监护进程及其他调速应用。"
            case 12: note = "超出当前安全范围，未锁定。"
            case 13: note = "控制来源已变化，已结束本次调速。"
            case 14: note = "实际转速未达到目标，已结束本次调速。"
            case 15: note = "热状态或温度异常，已取消调速。"
            case 18: note = "温度读数缺失，已取消调速。"
            default: note = "服务未确认锁定，请检查实际读数。"
            }
        }
        refresh()
        schedule()
    }

    func shutdown() {
        guard !stopped else { return }
        stopped = true
        lastCheck = nil
        observer?.cancel()
        if let sleepToken { NSWorkspace.shared.notificationCenter.removeObserver(sleepToken) }
        // The nonprivileged guard receives EOF and performs conditional release.
        // Even if both processes crash, heartbeat expiry belongs to the daemon.
        disconnect()
    }
}
