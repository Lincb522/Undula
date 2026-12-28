import Darwin
import Foundation
import Observation

/// Two in-memory endpoints only. The caller decides when to sample and when to stop.
@MainActor @Observable final class ProcessSnapshots {
    enum Kind: Sendable, Equatable { case existing, started, ended }

    struct Change: Identifiable, Sendable, Equatable {
        let id: RunningID
        let name: String
        let before: UInt64?
        let after: UInt64?
        let delta: Int64?
        let writtenBytes: UInt64?
        let kind: Kind
    }

    struct Reading: Sendable {
        let name: String
        let bytes: UInt64
        let written: UInt64
        let startedTicks: UInt64
    }

    struct Frame: Sendable {
        let date: Date
        let usedBytes: UInt64?
        let readings: [RunningID: Reading]
        // The raw table can contain a process whose footprint we couldn't read.
        // Store no names for these rows. An unreadable process has not necessarily exited.
        let uncertain: Set<pid_t>

        init(date: Date, usedBytes: UInt64?, readings: [RunningID: Reading], uncertain: Set<pid_t> = []) {
            self.date = date
            self.usedBytes = usedBytes
            self.readings = readings
            self.uncertain = uncertain
        }
    }

    private(set) var baseline: Frame?
    private(set) var latest: Frame?
    private(set) var changes: [Change] = []
    private(set) var loading = false
    private(set) var error: String?

    private let read: @Sendable () async throws -> Frame
    @ObservationIgnored private var active: Task<(Frame, [Change]), Error>?
    @ObservationIgnored private var generation = UUID()

    init(read: @escaping @Sendable () async throws -> Frame = { try ProcessSnapshots.capture() }) {
        self.read = read
    }

    func sample(reset: Bool = false) async {
        guard !loading, !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        loading = true
        error = nil
        defer {
            if generation == token {
                active = nil
                loading = false
            }
        }
        let origin = reset ? nil : baseline
        let worker = Task.detached(priority: .utility) { [read] in
            try Task.checkCancellation()
            let frame = try await read()
            try Task.checkCancellation()
            return (frame, Self.compare(origin ?? frame, frame))
        }
        active = worker
        do {
            let (new, differences) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, generation == token else { return }
            if origin == nil { baseline = new }
            latest = new
            changes = differences
        } catch {
            guard !Task.isCancelled, generation == token, !(error is CancellationError) else { return }
            self.error = "无法读取进程，请重试。"
        }
    }

    func clear() {
        generation = UUID()
        active?.cancel()
        active = nil
        loading = false
        baseline = nil
        latest = nil
        changes = []
        error = nil
    }

    nonisolated static func compare(_ first: Frame, _ last: Frame) -> [Change] {
        var result: [Change] = []
        result.reserveCapacity(last.readings.count)
        for (id, now) in last.readings {
            guard let old = first.readings[id] else {
                guard !first.uncertain.contains(id.pid) else { continue }
                result.append(Change(id: id, name: now.name, before: nil, after: now.bytes, delta: nil,
                                     writtenBytes: nil, kind: .started))
                continue
            }
            // The monotonic start token also protects against a wall clock adjustment.
            guard old.startedTicks == now.startedTicks else { continue }
            let growth = now.bytes >= old.bytes
            let distance = growth ? now.bytes - old.bytes : old.bytes - now.bytes
            let delta = Int64(exactly: distance).map { growth ? $0 : -$0 }
            let writes = now.written >= old.written ? now.written - old.written : nil
            result.append(Change(id: id, name: now.name, before: old.bytes, after: now.bytes,
                                 delta: delta, writtenBytes: writes, kind: .existing))
        }
        for (id, old) in first.readings where last.readings[id] == nil && !last.uncertain.contains(id.pid) {
            result.append(Change(id: id, name: old.name, before: old.bytes, after: nil,
                                 delta: nil, writtenBytes: nil, kind: .ended))
        }
        return result.sorted { a, b in
            let left = a.delta?.magnitude ?? 0, right = b.delta?.magnitude ?? 0
            if left != right { return left > right }
            let x = a.after ?? a.before ?? 0, y = b.after ?? b.before ?? 0
            if x != y { return x > y }
            if a.id.pid != b.id.pid { return a.id.pid < b.id.pid }
            return a.id.started < b.id.started
        }
    }

    nonisolated static func capture() throws -> Frame {
        let uid = getuid()
        guard uid > 0, uid == geteuid() else { throw CocoaError(.fileReadNoPermission) }
        let date = Date()
        let table = try ProcessReader.processTable()
        let used = MemoryReading.read()?.usedBytes
        var rows: [RunningID: Reading] = [:]
        var uncertain = Set<pid_t>()
        for item in table {
            try Task.checkCancellation()
            let pid = item.kp_proc.p_pid
            guard pid > 1 else { continue }
            let id = RunningID(pid: pid, start: item.kp_proc.p_un.__p_starttime)
            guard item.kp_eproc.e_ucred.cr_uid == uid, item.kp_proc.p_stat != SZOMB,
                  id.seconds > 0, let row = reading(id, uid: uid) else {
                uncertain.insert(pid)
                continue
            }
            rows[id] = row
        }
        guard !rows.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        return Frame(date: date, usedBytes: used, readings: rows, uncertain: uncertain)
    }

    nonisolated private static func reading(_ id: RunningID, uid: uid_t) -> Reading? {
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(id.pid, RUSAGE_INFO_V2, $0)
            }
        }
        // Bracket the rusage call between the raw process table and a fresh identity check.
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard status == 0, usage.ri_phys_footprint > 0, usage.ri_proc_start_abstime > 0,
              proc_pidinfo(id.pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, id.matches(bsd),
              bsd.pbi_uid == uid, bsd.pbi_ruid == uid, bsd.pbi_svuid == uid,
              bsd.pbi_flags & UInt32(PROC_FLAG_INEXIT | PROC_FLAG_SYSTEM | PROC_FLAG_PSUGID) == 0
        else { return nil }
        func name<T>(_ buffer: T) -> String {
            withUnsafeBytes(of: buffer) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let full = name(bsd.pbi_name)
        let label = full.isEmpty ? name(bsd.pbi_comm) : full
        return Reading(name: label.isEmpty ? "PID \(id.pid)" : label, bytes: usage.ri_phys_footprint,
                       written: usage.ri_diskio_byteswritten, startedTicks: usage.ri_proc_start_abstime)
    }
}
