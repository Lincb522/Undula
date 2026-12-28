import Darwin
import Foundation
import Observation

enum CleanupMode: String, CaseIterable, Identifiable {
    case memory = "内存清理"
    case disk = "磁盘清理"
    case mole = "Mole 深扫"
    var id: Self { self }
}

enum RAMSize {
    // Use the same binary scale as the overview.
    static func text(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        switch bytes {
        case 1_073_741_824...: return String(format: "%.2f GB", Double(bytes) / 1_073_741_824)
        case 1_048_576...: return String(format: "%.1f MB", Double(bytes) / 1_048_576)
        case 1_024...: return String(format: "%.0f KB", Double(bytes) / 1_024)
        default: return "\(bytes) B"
        }
    }
}

struct CacheResponse: Sendable {
    let status: kern_return_t
    var localBytes: UInt64? = nil

    /// Only this app's own malloc zones. No notification, global pressure, or memory allocation.
    static func releaseLocal() async -> Self {
        await Task.detached(priority: .userInitiated) {
            let bytes = malloc_zone_pressure_relief(nil, 0)
            return Self(status: KERN_SUCCESS, localBytes: UInt64(max(0, bytes)))
        }
        .value
    }
}

@MainActor protocol MemoryApplicationSource {
    func list() async throws -> [MemoryApplication]
    func requestQuit(_ app: MemoryApplication) -> Bool
    func hasExited(_ app: MemoryApplication) -> Bool
}
extension MemoryApplications: MemoryApplicationSource {}

enum CleanupRequest: Identifiable {
    var id: String {
        switch self {
        case .combined: return "combined"
        case .systemCache: return "systemCache"
        case .local: return "local"
        case .quit: return "quit"
        }
    }
    case local, systemCache, combined
    var isSystemCache: Bool {
        switch self {
        case .systemCache, .combined: true
        case .local, .quit: false
        }
    }

    static func selected(system: Bool, local: Bool) -> Self? {
        switch (system, local) {
        case (true, true): .combined
        case (true, false): .systemCache
        case (false, true): .local
        default: nil
        }
    }
    case quit([MemoryApplication])

    var question: String {
        switch self {
        case .combined: return "清理内存"
        case .systemCache: return "清理系统文件缓存？"
        case .local: return "清理 \(AppBrand.name) 内存？"
        case .quit(let apps): return "请求退出 \(apps.count) 个应用？"
        }
    }
    var explanation: String {
        switch self {
        case .combined:
            return "不会退出应用或删除文件。整机已用内存可能不变。"
        case .systemCache:
            return "将使用管理员权限运行 macOS 自带的 /usr/sbin/purge，刷新内存中的文件缓冲缓存。下次读文件可能变慢。不会释放应用正在使用的内存、删除文件或退出应用。"
        case .local:
            return "仅释放 \(AppBrand.name) 的闲置内存和进程列表缓存。不会退出应用，也不会删除文件。"
        case .quit:
            return "请先保存工作。若出现保存提示，请在对应应用中处理。未响应的应用不会被强制退出。"
        }
    }
    var action: String {
        switch self {
        case .systemCache, .combined: return "授权并清理"
        case .local: return "仅清理 \(AppBrand.name)"
        case .quit: return "请求退出"
        }
    }
}

struct QuitResult: Identifiable {
    enum State: String {
        case skipped = "已跳过"
        case refused = "未能请求退出"
        case waiting = "尚未退出"
        case exited = "已退出"
    }
    let id: RunningID
    let name: String
    let state: State
}

struct MemoryReport: Identifiable {
    let id = UUID()
    let date = Date()
    let cache: CacheResponse?
    let applications: [QuitResult]
    var localBefore: UInt64? = nil
    var localAfter: UInt64? = nil
    var system: SystemCacheResult? = nil
    var before: MemoryReading? = nil
    var after: MemoryReading? = nil

    // Only the allocator can attribute bytes to our request. Never substitute changes in
    // host pressure, process footprint or pages purged by other applications.
    var releasedBytes: UInt64? {
        guard let cache, cache.status == KERN_SUCCESS else { return nil }
        return cache.localBytes
    }

    var errorDetail: String? {
        if let detail = system?.errorDetail { return detail }
        guard let code = cache?.status, code != KERN_SUCCESS else { return nil }
        return code == KERN_NO_ACCESS ? "KERN_NO_ACCESS (8)" : "返回码 \(code)"
    }

    var summary: String {
        if let system { return system.title }
        if let cache {
            if cache.status == KERN_NO_ACCESS { return "未回收缓存" }
            guard let bytes = releasedBytes else { return "无法确认释放量" }
            return bytes > 0 ? "\(AppBrand.name) 释放 " + RAMSize.text(bytes) : "本次释放 0 B"
        }
        let count = applications.filter { $0.state == .exited }.count
        return "已退出 \(count) / \(applications.count) 个应用"
    }
}

@Observable @MainActor final class MemoryCleaner {
    private(set) var rows: [MemoryApplication] = []
    private(set) var loading = false
    private(set) var listFailed = false
    private(set) var selected: Set<RunningID> = []
    private(set) var progress: String?
    private(set) var report: MemoryReport?
    private(set) var sampledAt: Date?
    var busy: Bool { progress != nil }
    var picked: [MemoryApplication] { rows.filter { selected.contains($0.id) } }

    private let source: any MemoryApplicationSource
    private let footprint: () -> UInt64?
    private let reading: () -> MemoryReading?
    private let refreshSystem: () async -> SystemCacheResult
    private let releaseLocal: () async -> CacheResponse
    private let settle: Duration
    private let exitTimeout: Duration
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var exiting = false

    init(
        source: (any MemoryApplicationSource)? = nil,
        footprint: @escaping () -> UInt64? = { MemoryApplications.footprint(of: getpid()) },
        reading: @escaping () -> MemoryReading? = { MemoryReading.read() },
        releaseLocal: @escaping () async -> CacheResponse = { await CacheResponse.releaseLocal() },
        refreshSystem: @escaping () async -> SystemCacheResult = { await SystemCacheEngine.refresh() },
        settle: Duration = .milliseconds(1400), exitTimeout: Duration = .seconds(8)
    ) {
        self.source = source ?? MemoryApplications()
        self.footprint = footprint
        self.reading = reading
        self.releaseLocal = releaseLocal
        self.refreshSystem = refreshSystem
        self.settle = settle
        self.exitTimeout = exitTimeout
    }

    func toggle(_ id: RunningID) {
        guard !busy, !loading, rows.contains(where: { $0.id == id }) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func deselect() { selected.removeAll() }

    /// Refresh explicitly rather than reordering rows under a user's pointer.
    func refresh() async {
        guard !busy, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let apps = try await source.list()
            try Task.checkCancellation()
            rows = apps
            selected.formIntersection(apps.map(\.id))
            listFailed = false
            sampledAt = Date()
        } catch is CancellationError {
            return
        } catch {
            rows = []
            selected = []
            listFailed = true
            sampledAt = nil
        }
    }

    /// The confirmed job belongs to the app, independent of the dashboard's visibility.
    func start(_ request: CleanupRequest, inactiveTasks: @escaping @MainActor () -> TaskCenter? = { nil }) {
        guard !exiting, !busy, operation == nil else { return }
        operation = Task { [weak self] in
            guard let self else { return }
            defer { self.operation = nil }
            await self.perform(request, inactiveTasks: inactiveTasks)
        }
    }

    /// Let the cache engine interrupt its own authorization runner before termination.
    /// Never send signals to apps that were asked to quit.
    func cancelForExit() -> Task<Void, Never>? {
        exiting = true
        operation?.cancel()
        return operation
    }

    func perform(_ request: CleanupRequest, inactiveTasks: @MainActor () -> TaskCenter? = { nil }) async {
        guard !exiting, !busy, !Task.isCancelled else { return }
        switch request {
        case .combined, .systemCache:
            defer { progress = nil }
            progress = "等待管理员授权"
            let baseline = reading()
            let outcome = await refreshSystem()
            guard !Task.isCancelled else { return }
            guard outcome == .completed else {
                // Cancelling the system prompt cancels the entire operation.
                report = MemoryReport(cache: nil, applications: [], system: outcome)
                return
            }
            var local: CacheResponse?
            if case .combined = request {
                progress = "正在清理 Undula 闲置内存"
                inactiveTasks()?.releaseInactiveSnapshots()
                local = await releaseLocal()
                guard !Task.isCancelled else { return }
            }
            progress = "正在复测整机内存"
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            report = MemoryReport(cache: local, applications: [], system: outcome, before: baseline, after: reading())
        case .local:
            defer { progress = nil }
            progress = "正在释放 \(AppBrand.name) 闲置内存"
            let before = footprint()
            inactiveTasks()?.releaseInactiveSnapshots()
            let cache = await releaseLocal()
            guard !Task.isCancelled else { return }
            guard cache.status == KERN_SUCCESS, cache.localBytes != nil else {
                report = MemoryReport(cache: cache, applications: [])
                return
            }
            progress = "正在复测 \(AppBrand.name) 内存"
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            report = MemoryReport(
                cache: cache, applications: [], localBefore: before, localAfter: footprint())
        case .quit(let apps):
            guard !loading, !apps.isEmpty, Set(apps.map(\.id)) == selected, apps.count == selected.count else { return }
            defer { progress = nil }
            progress = "正在请求应用退出"
            let baseline = reading()
            var attempts = [RunningID: QuitResult.State]()
            for app in apps {
                guard !Task.isCancelled, !source.hasExited(app) else {
                    attempts[app.id] = .skipped
                    continue
                }
                attempts[app.id] = source.requestQuit(app) ? .waiting : .refused
            }
            let deadline = ContinuousClock.now.advanced(by: exitTimeout)
            while ContinuousClock.now < deadline && !Task.isCancelled {
                let pending = apps.contains { attempts[$0.id] == .waiting && !source.hasExited($0) }
                if !pending { break }
                progress = "等待应用退出，请处理保存提示"
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            selected = []
            let results = apps.map { app in
                let state = attempts[app.id] ?? .skipped
                let exited = state == .waiting && source.hasExited(app)
                return QuitResult(id: app.id, name: app.name, state: exited ? .exited : state)
            }
            if results.contains(where: { $0.state == .exited }) {
                progress = "正在复测整机内存"
                try? await Task.sleep(for: settle)
                guard !Task.isCancelled else { return }
            }
            report = MemoryReport(cache: nil, applications: results, before: baseline, after: reading())
            progress = nil
            await refresh()
        }
    }
}
