import AppKit
import Darwin

struct MemoryApplication: Identifiable, Sendable {
    let task: RunningTask
    let name: String
    /// Main process physical footprint only. Helpers may outlive their parent.
    let bytes: UInt64
    var id: RunningID { task.id }
    @MainActor var icon: NSImage? { task.app?.icon }
}

@MainActor final class MemoryApplications {
    private let reader = ProcessReader()

    func list() async throws -> [MemoryApplication] {
        let rows = try await reader.read(developerInfo: false)
        try Task.checkCancellation()
        let candidates = rows.compactMap { task -> MemoryApplication? in
            guard task.canQuit, task.app?.executableURL != nil,
                let footprint = Self.footprint(of: task.id.pid),
                let app = task.verifyQuitTarget()
            else { return nil }
            return MemoryApplication(task: task, name: app.localizedName ?? task.name, bytes: footprint)
        }
        return Self.ranked(candidates)
    }

    static func ranked(_ applications: [MemoryApplication]) -> [MemoryApplication] {
        var seen = Set<RunningID>()
        return
            applications
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id.pid < rhs.id.pid : order == .orderedAscending
            }
            .filter { seen.insert($0.id).inserted }
    }

    nonisolated static func footprint(of pid: pid_t) -> UInt64? {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        // Unavailable readings must not be mixed with resident byte counts.
        guard result == 0, usage.ri_phys_footprint > 0 else { return nil }
        return usage.ri_phys_footprint
    }

    /// A successful request does not imply termination. A save sheet may still be open.
    func requestQuit(_ app: MemoryApplication) -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as NSDictionary?,
            session[kCGSessionOnConsoleKey] as? Bool == true,
            session[kCGSessionUserIDKey] as? uid_t == app.task.uid,
            let original = app.task.verifyQuitTarget(), original.executableURL != nil
        else { return false }
        return original.terminate()
    }

    func hasExited(_ app: MemoryApplication) -> Bool {
        // Observe the original instance, not the current owner of the PID or bundle ID.
        // A failed permission check is not evidence that the application exited.
        app.task.app?.isTerminated == true
    }
}
