import AppKit
import Darwin
import IOKit
import IOKit.pwr_mgt
import Observation

struct WatchedProcess: Hashable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let pid: Int32
        let started: UInt64
    }
    let pid: Int32
    let name: String
    let started: UInt64  // UNIX microseconds, independent of executable name.
    var id: ID { ID(pid: pid, started: started) }

    enum State {
        case running(WatchedProcess)
        case gone, inaccessible
    }

    static func current(pid: Int32) -> WatchedProcess? {
        guard case .running(let result) = inspect(pid) else { return nil }
        return result
    }

    static func matching(_ task: RunningTask) -> WatchedProcess? {
        let key = task.id
        guard let current = current(pid: key.pid),
              key.seconds == current.started / 1_000_000,
              key.microseconds == current.started % 1_000_000 else { return nil }
        return WatchedProcess(pid: key.pid, name: task.app?.localizedName ?? task.name, started: current.started)
    }

    static func inspect(_ pid: Int32) -> State {
        guard pid > 1, pid != getpid() else { return .inaccessible }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return errno == ESRCH ? .gone : .inaccessible
        }
        let uid = getuid()
        guard info.pbi_pid == pid, info.pbi_uid == uid, info.pbi_ruid == uid,
              info.pbi_flags & UInt32(PROC_FLAG_SYSTEM | PROC_FLAG_PSUGID) == 0,
              info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1_000_000 else { return .inaccessible }
        guard info.pbi_status != SZOMB, info.pbi_flags & UInt32(PROC_FLAG_INEXIT) == 0 else { return .gone }
        func name<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let full = name(info.pbi_name)
        let label = full.isEmpty ? name(info.pbi_comm) : full
        let started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        return .running(WatchedProcess(pid: pid, name: label.isEmpty ? "PID \(pid)" : label, started: started))
    }
}

@MainActor @Observable final class RunWatch {
    enum Finish: Equatable, Sendable {
        case exited, timedOut, unavailable
    }

    struct Result: Identifiable, Sendable {
        let id = UUID()
        let process: WatchedProcess
        let startedAt: Date
        let endedAt: Date
        let reason: Finish
    }

    private(set) var active: WatchedProcess?
    private(set) var startedAt: Date?
    private(set) var deadline: Date?
    private(set) var keepingAwake = false
    private(set) var message: String?
    private(set) var history: [Result] = []
    @ObservationIgnored var onFinish: ((WatchedProcess, Finish) -> Void)?
    @ObservationIgnored private var session: Session?
    private let system: System

    init(system: System = System()) { self.system = system }

    func start(_ process: WatchedProcess, minutes: Int, keepAwake: Bool) {
        guard active == nil else {
            message = "请先停止当前守候"
            return
        }
        guard minutes > 0, minutes <= Int.max / 60_000_000_000 else {
            message = "请重新选择守候时长"
            return
        }
        guard case .running(let current) = system.inspect(process.pid), current.id == process.id else {
            message = "进程已结束或无法读取，请重新选择"
            return
        }
        let duration = Double(minutes) * 60
        let release = keepAwake ? system.acquire(duration) : nil
        guard !keepAwake || release != nil else {
            message = "无法保持唤醒，关闭此选项后再试"
            return
        }
        let now = system.now()
        let token = UUID()
        let cancel = system.subscribe(process.pid, duration) { [weak self] event in
            self?.receive(event, token: token)
        }
        session = Session(token: token) {
            cancel()
            release?()
        }
        active = process
        startedAt = now
        deadline = now.addingTimeInterval(duration)
        keepingAwake = release != nil
        message = nil
    }

    /// Cancels the observation only. The target process is never signalled.
    func stop() {
        session?.finish()
        session = nil
        active = nil
        startedAt = nil
        deadline = nil
        keepingAwake = false
        message = nil
    }

    private func receive(_ event: Signal, token: UUID) {
        guard session?.token == token, let active, let startedAt, let deadline else { return }
        let now = system.now()
        let state = system.inspect(active.pid)
        let reason: Finish
        if event == .deadline || now >= deadline {
            reason = .timedOut
        } else {
            switch state {
            case .gone:
                reason = .exited
            case .inaccessible:
                reason = event == .exit ? .exited : .unavailable
            case .running(let process):
                // A reused PID must never extend this watch. A positive kernel
                // exit event is still conclusive if the old PID was reassigned.
                if event == .exit { reason = .exited }
                else if process.id != active.id { reason = .unavailable }
                else { return }
            }
        }
        stop()
        let end = reason == .timedOut ? deadline : max(now, startedAt)
        history.insert(Result(process: active, startedAt: startedAt, endedAt: end, reason: reason), at: 0)
        if history.count > 12 { history.removeLast() }
        if reason == .unavailable { message = "无法继续读取这个进程" }
        onFinish?(active, reason)
    }

    // One owner for all outstanding resources, including if the model is discarded.
    private final class Session {
        let token: UUID
        private var cancel: (() -> Void)?
        init(token: UUID, cancel: @escaping () -> Void) {
            self.token = token
            self.cancel = cancel
        }
        func finish() {
            let action = cancel
            cancel = nil
            action?()
        }
        deinit { finish() }
    }

    enum Signal: Equatable, Sendable { case verify, exit, deadline }

    struct System {
        var now: () -> Date = Date.init
        var inspect: (Int32) -> WatchedProcess.State = WatchedProcess.inspect
        var acquire: (TimeInterval) -> (() -> Void)? = { duration in
            var id: IOPMAssertionID = 0
            // A system timeout also turns off the assertion if our main thread
            // is blocked. Never hold the display awake or include the process name.
            let result = IOPMAssertionCreateWithDescription(
                kIOPMAssertPreventUserIdleSystemSleep as CFString, "Undula · 等它跑完" as CFString,
                nil, nil, nil, duration, nil, &id)
            guard result == kIOReturnSuccess else { return nil }
            return { _ = IOPMAssertionRelease(id) }
        }
        var subscribe: @MainActor (Int32, TimeInterval, @escaping @MainActor (Signal) -> Void) -> () -> Void = {
            pid, duration, signal in
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            // Close the race between reading the PID and the kernel subscribing.
            source.setRegistrationHandler { Task { @MainActor in signal(.verify) } }
            source.setEventHandler { Task { @MainActor in signal(.exit) } }
            source.activate()
            let center = NSWorkspace.shared.notificationCenter
            let wake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in signal(.verify) }
            }
            let end = ContinuousClock.now.advanced(by: .seconds(duration))
            let timeout = Task { @MainActor in
                do { try await ContinuousClock().sleep(until: end) }
                catch { return }
                signal(.deadline)
            }
            return {
                source.cancel()
                timeout.cancel()
                center.removeObserver(wake)
            }
        }
    }
}
