import AppKit
import Darwin
import Observation

struct RunningID: Hashable, Sendable {
    let pid: pid_t
    let seconds: Int
    let microseconds: Int

    var started: Date { Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1e6) }

    init(pid: pid_t, start: timeval) {
        self.pid = pid
        seconds = start.tv_sec
        microseconds = Int(start.tv_usec)
    }

    func matches(_ bsd: proc_bsdinfo) -> Bool {
        bsd.pbi_pid == pid && bsd.pbi_start_tvsec == seconds && bsd.pbi_start_tvusec == microseconds
    }
}

struct RunningTask: Identifiable, Sendable {
    let id: RunningID
    let parent: pid_t
    let uid: uid_t
    let name: String
    let cpu: Double?
    let resident: UInt64?
    let threads: Int32?
    let app: NSRunningApplication?
    let tool: DeveloperTool?

    var cpuText: String { cpu.map { String(format: "%.1f%%", $0) } ?? "—" }
    var ramText: String {
        resident.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .memory) } ?? "—"
    }
    var owner: String { uid == getuid() ? "当前用户" : uid == 0 ? "系统" : "UID \(uid)" }

    func matches(_ term: String) -> Bool {
        term.isEmpty || name.localizedCaseInsensitiveContains(term) || String(id.pid).contains(term)
            || tool?.matches(term) == true || app?.localizedName?.localizedCaseInsensitiveContains(term) == true
    }

    // Keep the identity of the original application. Never send a signal to a bare PID.
    // Exclude daemons, helpers, system services, setuid processes and our own process.
    var canQuit: Bool {
        guard uid != 0, uid == getuid(), id.pid > 1, id.pid != getpid(), id.seconds > 0,
            let app, app.activationPolicy == .regular, !app.isTerminated,
            app.processIdentifier == id.pid, let bundle = app.bundleURL,
            bundle.pathExtension == "app", let identifier = app.bundleIdentifier,
            identifier != Bundle.main.bundleIdentifier
        else { return false }
        let path = bundle.standardizedFileURL.path
        return !path.hasPrefix("/System/Library/") && !path.hasPrefix("/Library/")
            && ![
                "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
                "com.apple.controlcenter", "com.apple.windowmanager",
            ]
            .contains(identifier.lowercased())
    }

    func verifyQuitTarget() -> NSRunningApplication? {
        guard canQuit, let app, let current = NSRunningApplication(processIdentifier: id.pid),
            current == app, current.executableURL == app.executableURL
        else { return nil }
        var bsd = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
        let unsafeFlags = UInt32(PROC_FLAG_SYSTEM | PROC_FLAG_PSUGID | PROC_FLAG_INEXIT)
        guard proc_pidinfo(id.pid, PROC_PIDTBSDINFO, 0, &bsd, bytes) == bytes, id.matches(bsd),
            bsd.pbi_uid == uid, bsd.pbi_ruid == uid, bsd.pbi_svuid == uid,
            bsd.pbi_flags & unsafeFlags == 0, !app.isTerminated
        else { return nil }
        return app
    }
}

enum TaskSort: String, CaseIterable {
    case name = "进程"
    case pid = "PID"
    case cpu = "CPU"
    case memory = "内存"

    func sorted(_ rows: [RunningTask], ascending: Bool) -> [RunningTask] {
        rows.sorted { a, b in
            let x = ascending ? a : b
            let y = ascending ? b : a
            switch self {
            case .name:
                let comparison = x.name.localizedStandardCompare(y.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            case .cpu:
                if a.cpu == nil || b.cpu == nil {
                    if a.cpu != b.cpu { return a.cpu != nil }
                    if a.resident != b.resident { return (a.resident ?? 0) > (b.resident ?? 0) }
                } else if let u = x.cpu, let v = y.cpu, u != v {
                    return u < v
                }
            case .memory:
                if a.resident == nil || b.resident == nil {
                    if a.resident != b.resident { return a.resident != nil }
                } else if let u = x.resident, let v = y.resident, u != v {
                    return u < v
                }
            case .pid: return x.id.pid < y.id.pid
            }
            return a.id.pid < b.id.pid
        }
    }
}

actor ProcessReader {
    private struct Sample {
        let ticks: UInt64
        let at: UInt64
    }
    private var previous: [RunningID: Sample] = [:]
    private var previousTime: TimeInterval = 0

    // KERN_PROC_ALL also returns processes whose task statistics we cannot inspect.
    static func processTable() throws -> [kinfo_proc] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { break }
            var table = [kinfo_proc](repeating: .init(), count: size / stride + 64)
            size = table.count * stride
            let result = table.withUnsafeMutableBytes { sysctl(&mib, 4, $0.baseAddress, &size, nil, 0) }
            if result == 0 {
                table.removeLast(table.count - size / stride)
                return table
            }
            if errno != ENOMEM { break }
        }
        throw CocoaError(.fileReadNoPermission)
    }

    private static func readName<T>(_ name: T) -> String {
        withUnsafeBytes(of: name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func read(developerInfo: Bool, maxGap: TimeInterval = 5) throws -> [RunningTask] {
        try Task.checkCancellation()
        let table = try Self.processTable()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.processIdentifier > 1 && $0.activationPolicy == .regular }
        let byPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [RunningID: Sample] = [:]
        var result: [RunningTask] = []
        result.reserveCapacity(table.count)
        let time = ProcessInfo.processInfo.systemUptime
        if !(0...maxGap).contains(time - previousTime) { previous.removeAll() }
        for item in table {
            try Task.checkCancellation()
            let pid = item.kp_proc.p_pid
            guard pid >= 0, item.kp_proc.p_stat != SZOMB else { continue }
            let id = RunningID(pid: pid, start: item.kp_proc.p_un.__p_starttime)
            let uid = item.kp_eproc.e_ucred.cr_uid
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            let accessible = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size
            var name = Self.readName(item.kp_proc.p_comm)
            var cpu: Double?
            if accessible {
                guard id.matches(info.pbsd), info.pbsd.pbi_uid == uid else { continue }
                let full = Self.readName(info.pbsd.pbi_name)
                if !full.isEmpty { name = full }
                let now = mach_absolute_time()
                let ticks = info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system
                // Both counters are in Mach absolute time units. One full core is 100%.
                if let old = previous[id], now > old.at, ticks >= old.ticks {
                    cpu = Double(ticks - old.ticks) * 100 / Double(now - old.at)
                }
                next[id] = Sample(ticks: ticks, at: now)
            }
            let tool =
                developerInfo && uid == getuid()
                ? DeveloperTool.identify(name: name, id: id) : nil
            result.append(
                RunningTask(
                    id: id, parent: item.kp_eproc.e_ppid, uid: uid,
                    name: name.isEmpty ? "PID \(pid)" : name, cpu: cpu,
                    resident: accessible ? info.ptinfo.pti_resident_size : nil,
                    threads: accessible ? info.ptinfo.pti_threadnum : nil,
                    app: accessible ? byPID[pid] : nil, tool: tool))
        }
        previous = next
        previousTime = time
        return result
    }
}

@MainActor @Observable final class TaskCenter {
    private static let directoryKey = "xcode.history.customDerivedDataPath"
    private let defaults: UserDefaults
    private let reader = ProcessReader()
    private let history = BuildHistory()
    private(set) var rows: [RunningTask] = []
    private(set) var failed = false
    private(set) var snapshotDate: Date?
    private(set) var logs: [BuildRecord] = []
    private(set) var logNotice: String?
    private(set) var root: URL
    private(set) var usesCustomDirectory = false
    private(set) var buildSources: [BuildFolder] = []
    @ObservationIgnored private var recentLocations = [URL]()
    @ObservationIgnored private var directoryVersion = UUID()
    var sourceLabel: String {
        if usesCustomDirectory { return "手动选择" }
        if buildSources.count > 1 { return "自动 · \(buildSources.count) 个目录" }
        if let source = buildSources.first { return "自动 · " + source.origin.rawValue }
        return "自动查找"
    }
    enum DocumentsAccess { case idle, requesting, allowed, blocked }
    private(set) var documentsAccess: DocumentsAccess = .idle
    var needsDocuments: Bool {
        guard !usesCustomDirectory, documentsAccess != .allowed else { return false }
        let prefix = BuildDiscovery.documents.path + "/"
        return !buildSources.contains(where: { $0.url.path.hasPrefix(prefix) })
    }

    func requestDocuments(access: @escaping @Sendable () -> Bool = { BuildDiscovery.requestDocuments() }) async {
        guard needsDocuments, documentsAccess != .requesting else { return }
        documentsAccess = .requesting
        let allowed = await Task.detached(priority: .userInitiated, operation: access).value
        documentsAccess = allowed ? .allowed : .blocked
    }

    private(set) var loadingHistory = false
    @ObservationIgnored private var generation = UUID()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Keep the user's choice even when an external drive is temporarily offline.
        if let path = defaults.string(forKey: Self.directoryKey), path.hasPrefix("/") {
            root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            usesCustomDirectory = true
        } else {
            root = BuildHistory.defaultDirectory.standardizedFileURL
        }
    }

    func watch(xcode: Bool, continuous: Bool = true) async {
        let token = UUID()
        generation = token
        defer { if generation == token { loadingHistory = false } }
        var cycle = 0
        while !Task.isCancelled && token == generation {
            do {
                let snapshot = try await reader.read(developerInfo: xcode)
                guard !Task.isCancelled, token == generation else { return }
                rows = snapshot
                snapshotDate = Date()
                failed = false
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                rows = []
                failed = true
            }
            if xcode {
                let live = rows.compactMap { $0.tool?.buildDirectory }
                let found = live.contains { !recentLocations.contains($0) }
                if !live.isEmpty {
                    var seen = Set<String>()
                    recentLocations = Array((live + recentLocations).filter { seen.insert($0.path).inserted }.prefix(24))
                }
                if cycle % 8 == 0 || (found && !usesCustomDirectory) {
                    loadingHistory = true
                    let version = directoryVersion
                    let output = await buildReport(refresh: cycle == 0)
                    guard !Task.isCancelled, token == generation else { return }
                    if version == directoryVersion {
                        logs = output.records
                        logNotice = output.notice
                    }
                    loadingHistory = false
                }
            }
            cycle += 1
            let warmup = cycle == 1 && !rows.isEmpty && !rows.contains { $0.cpu != nil }
            if !continuous && !warmup { return }
            do { try await Task.sleep(for: warmup ? .milliseconds(450) : .seconds(2)) } catch { return }
        }
    }

    /// These are in-memory copies only. Both pages read fresh data when opened again.
    func releaseInactiveSnapshots() {
        generation = UUID()
        snapshotDate = nil
        rows.removeAll(keepingCapacity: false)
        logs.removeAll(keepingCapacity: false)
        logNotice = nil
        loadingHistory = false
    }

    /// The Xcode page and build insights use the same source list.
    func buildReport(refresh: Bool = true) async -> BuildHistory.Output {
        let version = directoryVersion
        if usesCustomDirectory { return await history.read(from: root) }
        let candidates = await history.discover(active: recentLocations, refresh: refresh)
        guard !Task.isCancelled, version == directoryVersion else { return .init(records: [], notice: nil) }
        let report = await history.aggregate(candidates)
        guard !Task.isCancelled, version == directoryVersion else { return .init(records: [], notice: nil) }
        buildSources = report.sources
        root = buildSources.first?.url ?? candidates.first(where: { $0.origin == .xcode || $0.origin == .environment })?.url
            ?? BuildHistory.defaultDirectory.standardizedFileURL
        return report
    }

    func setDirectory(_ newRoot: URL, manual: Bool = false) {
        guard newRoot.isFileURL else { return }
        directoryVersion = UUID()
        root = newRoot.standardizedFileURL
        usesCustomDirectory = manual || root.path != BuildHistory.defaultDirectory.standardizedFileURL.path
        if usesCustomDirectory {
            defaults.set(root.path, forKey: Self.directoryKey)
        } else {
            defaults.removeObject(forKey: Self.directoryKey)
        }
        buildSources = []
        logs = []
        logNotice = nil
    }

    func useAutomaticDirectory() {
        setDirectory(BuildHistory.defaultDirectory)
    }
}
