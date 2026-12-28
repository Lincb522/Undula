import AppKit
import Observation

/// At most one hour of user-initiated accounting. Counter deltas come from
/// ri_diskio_byteswritten. They are not a measure of physical flash wear.
@MainActor @Observable final class WriteTracker {
    typealias Frame = ProcessSnapshots.Frame
    struct Owner: Hashable, Sendable {
        let id: RunningID
        let startedTicks: UInt64
        var pid: Int32 { id.pid }

        func process() -> WatchedProcess? {
            guard let process = WatchedProcess.current(pid: pid),
                  process.started / 1_000_000 == id.seconds,
                  process.started % 1_000_000 == id.microseconds else { return nil }
            return process
        }
    }

    struct Writer: Identifiable {
        let id: Owner
        var name: String
        var bytes: UInt64 = 0
        var peak: Double = 0
        var peakAt: Date?
    }

    struct Bucket {
        let date: Date
        let rate: Double?
        let rates: [Owner: Double]
        func value(for owner: Owner?) -> Double? {
            if let owner { return rates[owner] }
            return rate
        }
    }

    static let maxWriters = 512
    static let maxBuckets = 60

    private(set) var isRunning = false
    private(set) var startedAt: Date?
    private(set) var sampledAt: Date?
    private(set) var writers: [Writer] = []
    private(set) var buckets: [Bucket] = []
    private(set) var total: UInt64 = 0
    private(set) var peak: Double = 0
    private(set) var peakAt: Date?
    private(set) var clipped = false
    private(set) var notice: String?
    var canAutoStart: Bool { !isRunning && startedAt == nil }

    @ObservationIgnored private var baseline: Frame?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var observer: WriteSleepObserver?
    @ObservationIgnored private var lastReset = ContinuousClock.now
    private let source: @Sendable () throws -> Frame
    private let center: NotificationCenter?

    init(center: NotificationCenter? = nil,
         read: @escaping @Sendable () throws -> Frame = { try ProcessSnapshots.capture() }) {
        self.center = center
        source = read
    }

    func start() {
        guard canAutoStart else { return }
        let token = UUID()
        generation = token
        startedAt = Date()
        isRunning = true
        let deadline = ContinuousClock.now.advanced(by: .seconds(3600))
        observer = WriteSleepObserver(center ?? NSWorkspace.shared.notificationCenter) { [weak self] in
            guard let self, self.generation == token else { return }
            self.baseline = nil
            self.lastReset = .now
        }
        // No additional process launches and no timer while the tool is idle.
        worker = Task.detached(priority: .utility) { [weak self, source] in
            while !Task.isCancelled && ContinuousClock.now < deadline {
                let began = ContinuousClock.now
                let next = began.advanced(by: .seconds(5))
                do {
                    let frame = try source()
                    guard !Task.isCancelled, let self else { return }
                    await self.receive(frame, began: began, token: token)
                } catch {
                    if !Task.isCancelled { await self?.failed(token) }
                    return
                }
                do { try await ContinuousClock().sleep(until: min(next, deadline)) }
                catch { return }
            }
            if !Task.isCancelled { await self?.finish(token) }
        }
    }

    private func receive(_ frame: Frame, began: ContinuousClock.Instant, token: UUID) {
        guard generation == token, began >= lastReset else { return }
        ingest(frame)
    }

    private func failed(_ token: UUID) {
        guard generation == token else { return }
        stop()
        notice = "无法读取进程"
    }

    private func finish(_ token: UUID) {
        guard generation == token else { return }
        stop()
        notice = "已满 1 小时"
    }

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        observer = nil
        baseline = nil
        isRunning = false
    }

    deinit { worker?.cancel() }

    func clear() {
        stop()
        startedAt = nil
        sampledAt = nil
        total = 0
        peak = 0
        peakAt = nil
        clipped = false
        writers = []
        buckets = []
        notice = nil
    }

    func ingest(_ frame: Frame) {
        if startedAt == nil { startedAt = frame.date }
        let first = sampledAt == nil
        sampledAt = frame.date
        let prior = baseline
        baseline = frame
        let interval = frame.date.timeIntervalSince(prior?.date ?? frame.date)
        guard let prior, (0.1...8).contains(interval) else {
            if !first { append(Bucket(date: frame.date, rate: nil, rates: [:])) }
            return
        }

        var totals = Dictionary(uniqueKeysWithValues: writers.map { ($0.id, $0) })
        var rates = [Owner: Double]()
        var count: UInt64 = 0
        var matched = false
        for (id, now) in frame.readings {
            guard let before = prior.readings[id], before.startedTicks == now.startedTicks,
                  now.written >= before.written else { continue }
            matched = true
            let owner = Owner(id: id, startedTicks: now.startedTicks)
            let written = now.written - before.written
            if written == 0 {
                if totals[owner] != nil { rates[owner] = 0 }
                continue
            }
            let rate = Double(written) / interval
            count = Self.add(count, written)
            rates[owner] = rate
            var writer = totals[owner] ?? Writer(id: owner, name: now.name)
            writer.name = now.name
            writer.bytes = Self.add(writer.bytes, written)
            if rate > writer.peak {
                writer.peak = rate
                writer.peakAt = frame.date
            }
            totals[owner] = writer
        }

        let order = totals.values.sorted { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            if a.id.pid != b.id.pid { return a.id.pid < b.id.pid }
            return a.id.startedTicks < b.id.startedTicks
        }
        writers = Array(order.prefix(Self.maxWriters))
        if order.count > Self.maxWriters {
            clipped = true
            let retained = Set(writers.map(\.id))
            rates = rates.filter { retained.contains($0.key) }
        }
        let rate = matched ? Double(count) / interval : nil
        total = Self.add(total, count)
        if let rate, rate > peak { peak = rate; peakAt = frame.date }
        append(Bucket(date: frame.date, rate: rate, rates: rates))
    }

    private func append(_ bucket: Bucket) {
        buckets.append(bucket)
        if buckets.count > Self.maxBuckets { buckets.removeFirst() }
    }

    private static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let result = a.addingReportingOverflow(b)
        return result.overflow ? .max : result.partialValue
    }
}

/// Invalidate both the baseline and any in-flight sample across even a short sleep.
private final class WriteSleepObserver {
    let center: NotificationCenter
    var tokens: [NSObjectProtocol] = []
    @MainActor init(_ center: NotificationCenter, reset: @escaping @MainActor @Sendable () -> Void) {
        self.center = center
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { reset() }
            })
        }
    }
    deinit { for token in tokens { center.removeObserver(token) } }
}
