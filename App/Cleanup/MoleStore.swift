import Foundation
import Observation

@MainActor @Observable final class MoleStore {
    enum Phase { case idle, scanning, ready, moving, failed }
    typealias Preview = @Sendable (@escaping @Sendable (String) -> Void) async throws -> MoleRunner.Preview
    typealias Move = @Sendable (URL) throws -> Void
    private let policy: MolePolicy
    private let preview: Preview
    private let move: Move
    @ObservationIgnored private(set) var operation: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored var didMove: ((Set<String>) -> Void)?
    private(set) var phase = Phase.idle
    private(set) var items = [MoleItem]()
    private(set) var status = ""
    private(set) var issues = [String]()
    var selected = Set<String>()
    var running: Bool { phase == .scanning || phase == .moving }
    var picked: [MoleItem] { items.filter { $0.reason == nil && selected.contains($0.id) } }
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var eligibleBytes: Int64 { items.reduce(0) { $0 + ($1.reason == nil ? $1.size : 0) } }

    init(policy: MolePolicy = MolePolicy(),
         preview: @escaping Preview = { try await MoleRunner().preview(progress: $0) },
         move: @escaping Move = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.policy = policy
        self.preview = preview
        self.move = move
    }

    func bytes(_ number: Int64) -> String { ByteCountFormatter.string(fromByteCount: number, countStyle: .file) }
    func scan() { begin([]) }
    func cancel() {
        guard running else { return }
        status = "正在取消"
        operation?.cancel()
    }
    func cancelForExit() -> Task<Void, Never>? {
        cancel()
        return operation
    }
    func trash(_ confirmed: [MoleItem]) {
        guard phase == .ready, !confirmed.isEmpty, confirmed == picked else { return }
        begin(confirmed)
    }
    func invalidateAfterDiskChange() {
        guard phase == .ready else { return }
        selected = []
        items = []
        issues = []
        phase = .idle
    }

    private func begin(_ batch: [MoleItem]) {
        guard !running, operation == nil else { return }
        let scanning = batch.isEmpty
        let token = UUID()
        generation = token
        if scanning {
            selected = []
            items = []
            issues = []
        }
        phase = scanning ? .scanning : .moving
        status = scanning ? "正在启动 Mole" : "正在复查 \(batch.count) 项"
        let update: @Sendable (String) -> Void = { [weak self] step in
            Task { @MainActor in
                guard let self, self.generation == token, self.running, self.operation?.isCancelled == false else { return }
                self.status = scanning ? step : "复查 · " + step
            }
        }
        operation = Task {
            defer { generation = UUID(); operation = nil }
            do {
                let (report, outcome) = try await Self.run(policy, preview, move, batch, update)
                if scanning { try Task.checkCancellation() }
                items = report.items.filter { !outcome.moved.contains($0.id) }
                selected = []
                issues = outcome.issues + report.issues
                let eligible = items.filter { $0.reason == nil }.count
                issues.append("按路径和文件标识去重，文件夹的大小包含其中的文件。")
                issues.append("仅预览用户目录和开发缓存。系统、废纸篓和正在使用的部分缓存已排除。")
                issues.append("模拟器设备数据只显示占用，不计入可选容量。")
                if scanning {
                    status = "共 \(items.count) 项 · 可选 \(eligible) 项 · 仅查看 \(items.count - eligible) 项"
                } else {
                    if !outcome.moved.isEmpty { didMove?(outcome.moved) }
                    let skip = batch.count - outcome.moved.count
                    status = (Task.isCancelled ? "已取消 · " : "") + "已移到废纸篓 \(outcome.moved.count) 项 · 跳过 \(skip) 项"
                    issues.insert("清空废纸篓后才会释放空间。未移走的项目按复查结果显示。", at: 0)
                }
                phase = .ready
            } catch is CancellationError {
                phase = scanning ? .idle : .ready
                status = scanning ? "已取消扫描" : "已取消复查，未移动文件"
            } catch {
                status = error.localizedDescription
                if !scanning {
                    status = "复查失败，未移动文件"
                    issues = [error.localizedDescription] + issues
                }
                phase = scanning ? .failed : .ready
            }
        }
    }

    // File metadata, process snapshots and the blocking move run off the UI executor.
    // Returning a partial outcome after cancellation keeps already moved items accurate.
    private nonisolated static func run(_ policy: MolePolicy, _ preview: Preview, _ move: Move,
                                        _ batch: [MoleItem], _ progress: @escaping @Sendable (String) -> Void)
        async throws -> (MoleReport, MoleOutcome) {
        let output = try await preview(progress)
        try Task.checkCancellation()
        progress("正在核对目录")
        var report = try policy.inspect(output.ledger)
        if let apps = output.deferred { report.issues.insert("Mole 在本次扫描中跳过了 " + apps + "。", at: 0) }
        try Task.checkCancellation()
        if batch.isEmpty { return (report, MoleOutcome()) }
        progress("正在移到废纸篓")
        let result = policy.move(batch, verified: report.items, move: move)
        return (report, result)
    }
}
