import AppKit
import Foundation
import Observation

/// Keep a grant only while this folder is selected. A non-sandboxed local URL can already be
/// readable without acquiring a scope, so the engine verifies actual access in either case.
private final class CleanupDirectoryAccess {
    let url: URL
    private let acquired: Bool

    init(_ url: URL) {
        self.url = url
        acquired = url.startAccessingSecurityScopedResource()
    }
    deinit { if acquired { url.stopAccessingSecurityScopedResource() } }
}

@MainActor @Observable final class CleaningStore {
    var days = 7
    let mole = MoleStore()
    private(set) var diskBusy = false
    var running: Bool { diskBusy || mole.running }
    var scanned = false
    var status = "修改和访问都早于 7 天"
    var filter: CleanKind?
    var files: [StaleFile] = [] {
        didSet {
            total = files.reduce(0) { $0 + $1.size }
            categories = Dictionary(grouping: files, by: \.kind)
            refreshPicked()
        }
    }
    var selected = Set<String>() { didSet { refreshPicked() } }
    var categories = [CleanKind: [StaleFile]]()
    var errors = [String]()
    var confirmed = [StaleFile]()
    private var cutoff = Date.distantPast
    private var operation: Task<Void, Never>?
    private var engine: CleanupEngine
    @ObservationIgnored private var directoryAccess: CleanupDirectoryAccess?
    private(set) var folderNotice: String?
    private(set) var scanNotices = [String]()
    var buildDirectory: URL? { engine.selectedBuilds }
    private(set) var checked = 0
    private(set) var hits = 0
    private(set) var buildCount = 0
    private(set) var scanningKind: CleanKind?
    private var stats = [String]()
    private var unreadable = 0
    @ObservationIgnored private var runID = UUID()
    var issues: [String] { errors + stats + scanNotices }
    var emptyMessage: String {
        if files.isEmpty && hits > 0 { return "本次扫描列出的文件已移到废纸篓。" }
        if filter == .builds && buildCount == 0 { return "没有发现构建目录，可手动选择 DerivedData 或单个工程的构建目录。" }
        if checked == 0 {
            return unreadable > 0 ? "无法读取扫描目录，请查看扫描详情。" : "所选范围内没有发现文件。"
        }
        if filter == nil && buildCount == 0 && files.isEmpty {
            return "没有符合条件的旧文件。未发现 Xcode 构建目录，可在修改范围中选择。"
        }
        let subject = filter?.rawValue ?? "文件"
        return "没有超过 \(days) 天未使用的可清理" + subject + (unreadable > 0 ? "，部分位置未能读取。" : "。")
    }

    init(engine: CleanupEngine = CleanupEngine()) {
        self.engine = engine
        mole.didMove = { [weak self] paths in
            guard let self, !self.files.isEmpty else { return }
            let ids = Set(self.files.compactMap { file in
                paths.contains(where: { file.id == $0 || file.id.hasPrefix($0 + "/") }) ? file.id : nil
            })
            guard !ids.isEmpty else { return }
            self.files.removeAll { ids.contains($0.id) }
            self.confirmed.removeAll { ids.contains($0.id) }
            self.selected.subtract(ids)
            self.status = "Mole 已移走其中 \(ids.count) 项"
        }
    }
    var visible: [StaleFile] { filter.map { categories[$0] ?? [] } ?? files }
    private(set) var total: Int64 = 0
    private(set) var picked: [StaleFile] = []
    private func refreshPicked() {
        picked = selected.isEmpty ? [] : files.filter { selected.contains($0.id) }
    }
    func changeDays(_ value: Int) {
        guard !running, value != days, [1, 7, 30, 90, 180].contains(value) else { return }
        days = value
        if scanned { scan() } else { reset() }
    }
    func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    func reset() {
        runID = UUID()
        checked = 0
        hits = 0
        buildCount = 0
        scanningKind = nil
        unreadable = 0
        stats = []
        filter = nil
        folderNotice = nil
        scanNotices = []
        selected = []
        confirmed = []
        files = []
        errors = []
        scanned = false
        status = "修改和访问都早于 \(days) 天"
    }
    func cancel() { operation?.cancel() }

    func chooseBuildDirectory(_ url: URL) {
        guard !running else { return }
        let access = CleanupDirectoryAccess(url)
        let previous = engine
        diskBusy = true
        folderNotice = nil
        status = "正在核对构建目录"
        let job = Task.detached(priority: .utility) {
            try previous.selectingBuilds(url)
        }
        operation = Task {
            defer {
                operation = nil
                diskBusy = false
            }
            do {
                let next = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: {
                    job.cancel()
                }
                try Task.checkCancellation()
                engine = next
                directoryAccess = access
                reset()
                status = "已选择构建目录，仅本次运行有效。"
            } catch is CancellationError {
                status = "已取消，原清理范围不变。"
            } catch {
                status = "未更改清理范围。"
                folderNotice = error.localizedDescription
            }
        }
    }

    func restoreBuildDirectory() {
        guard !running else { return }
        engine = engine.defaultBuilds()
        directoryAccess = nil
        reset()
        status = "已恢复自动查找构建目录。"
    }

    func scan() {
        guard !running else { return }
        reset()
        diskBusy = true
        status = "正在检查文件"
        cutoff = Date().addingTimeInterval(-Double(days * 86400))
        let date = cutoff
        let engine = engine
        let token = runID
        let job = Task.detached(priority: .utility) {
            try engine.scan(cutoff: date) { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.running, self.runID == token, progress.checked >= self.checked else { return }
                    self.scanningKind = progress.kind
                    self.checked = progress.checked
                    self.hits = progress.hits
                    self.buildCount = progress.buildCount
                    self.status = "正在检查" + progress.kind.rawValue
                }
            }
        }
        operation = Task {
            defer {
                runID = UUID()
                diskBusy = false
                scanningKind = nil
                operation = nil
            }
            do {
                let report = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: {
                    job.cancel()
                }
                try Task.checkCancellation()
                checked = report.checked
                hits = report.files.count
                buildCount = report.buildCount
                unreadable = report.inaccessible
                scanNotices = report.notices
                files = report.files
                scanned = true
                status = "检查 \(checked) 项 · 找到 \(hits) 项"
                if report.limited { status = "已达 30,000 项上限" }
                stats = ["共检查 \(checked) 项，找到 \(hits) 个文件，跳过 \(unreadable) 个位置。"]
                for kind in CleanKind.allCases {
                    let count = report.inspected[kind] ?? 0
                    let matches = categories[kind] ?? []
                    let scope = kind == .builds ? " · \(buildCount) 个目录" : ""
                    stats.append(kind.rawValue + scope + " · 检查 \(count) 项 · 符合 \(matches.count) 项 · "
                        + bytes(matches.reduce(0) { $0 + $1.size }))
                }
                let recent = report.recent.values.reduce(0, +)
                stats.append("最近 \(days) 天修改过的 \(recent) 个文件已排除。")
                stats.append("近期访问过的文件、链接和未识别的格式也不会列出。")
                if report.limited { stats.append("本次最多显示 30,000 项，处理后可继续扫描。") }
                if files.contains(where: { $0.kind == .caches && RecognizedCache.requiresChromeClosed($0.relative) }) {
                    stats.append("Chrome 运行时会跳过它的缓存，其他项目仍可移到废纸篓。")
                }
            } catch is CancellationError {
                status = "已取消扫描"
            } catch {
                status = "扫描未完成"
                folderNotice = error.localizedDescription
            }
        }
    }
    func trash() {
        guard !running, !confirmed.isEmpty else { return }
        let batch = confirmed.filter { selected.contains($0.id) }
        confirmed = []
        diskBusy = true
        errors = []
        let engine = engine
        let date = cutoff
        status = "正在移到废纸篓"
        let token = runID
        let job = Task.detached(priority: .utility) {
            engine.trash(
                batch, cutoff: date,
                progress: { [weak self] count in
                    Task { @MainActor in
                        if let self, self.running, self.runID == token { self.status = "正在移到废纸篓 · \(count) / \(batch.count)" }
                    }
                })
        }
        operation = Task {
            let report = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            let gone = Set(report.moved.map(\.id))
            runID = UUID()
            selected = []
            files.removeAll { gone.contains($0.id) }
            if !gone.isEmpty { mole.invalidateAfterDiskChange() }
            errors = report.errors
            let skipped = report.skipped.count
            status = skipped == 0 ? "已移到废纸篓 \(gone.count) 项" : "移走 \(gone.count) 项 · 跳过 \(skipped) 项"
            if skipped > 0 && errors.isEmpty { errors.append("有 \(skipped) 项已变化、不可读或操作被取消，请重新扫描。") }
            stats.insert("本次移到废纸篓 \(gone.count) 项，剩余 \(files.count) 项。以下是扫描时的统计。", at: 0)
            diskBusy = false
            operation = nil
        }
    }
}
