import AppKit
import XCTest

@testable import Qifu

final class MemoryApplicationsTests: XCTestCase {
    private func sample(pid: pid_t, started: Int = 100, bytes: UInt64) -> MemoryApplication {
        let id = RunningID(pid: pid, start: timeval(tv_sec: started, tv_usec: 0))
        let task = RunningTask(
            id: id, parent: 1, uid: getuid(), name: "Editor", cpu: nil, resident: nil, threads: nil,
            app: nil, tool: nil)
        return MemoryApplication(task: task, name: "Editor", bytes: bytes)
    }

    @MainActor func testRankingDeduplicatesOnlyIdenticalInstances() {
        let smaller = sample(pid: 53, bytes: 800)
        let tie = sample(pid: 52, bytes: 800)
        let larger = sample(pid: 54, bytes: 1200)
        let rows = MemoryApplications.ranked([smaller, tie, larger, smaller])
        XCTAssertEqual(rows.map(\.id), [larger.id, tie.id, smaller.id])
    }

    @MainActor func testSelectionDoesNotTransferToNewInstanceUsingSamePID() {
        let original = sample(pid: 100, started: 1, bytes: 1200)
        let relaunched = sample(pid: 100, started: 2, bytes: 1200)
        let selection = Set([original.id])
        XCTAssertFalse(selection.contains(relaunched.id))
    }

    @MainActor func testMissingApplicationIsNotEvidenceOfExit() {
        let unavailable = sample(pid: 0, bytes: 1)
        XCTAssertNil(unavailable.task.verifyQuitTarget())
        XCTAssertFalse(MemoryApplications().hasExited(unavailable))
    }
}
