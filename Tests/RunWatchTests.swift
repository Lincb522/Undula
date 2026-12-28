import Darwin
import Foundation
import XCTest

@testable import Qifu

private final class WatchFixture {
    let process = WatchedProcess(pid: 707, name: "Build", started: 10_000_003)
    var now = Date(timeIntervalSince1970: 100)
    var status: WatchedProcess.State?
    var grantsAssertion = true
    var requests: [TimeInterval] = []
    var releases = 0
    var cancellations = 0
    var signals: [@MainActor (RunWatch.Signal) -> Void] = []

    @MainActor func makeWatch() -> RunWatch {
        var system = RunWatch.System()
        system.now = { self.now }
        system.inspect = { _ in self.status ?? .running(self.process) }
        system.acquire = { seconds in
            self.requests.append(seconds)
            guard self.grantsAssertion else { return nil }
            return { self.releases += 1 }
        }
        system.subscribe = { _, _, signal in
            self.signals.append(signal)
            return { self.cancellations += 1 }
        }
        return RunWatch(system: system)
    }
}

final class RunWatchTests: XCTestCase {
    @MainActor func testExitReleasesBeforeCallbackAndOnlyOnce() {
        let f = WatchFixture()
        let watch = f.makeWatch()
        var reasons: [RunWatch.Finish] = []
        watch.onFinish = { process, finish in
            XCTAssertEqual(f.releases, 1)
            XCTAssertEqual(f.cancellations, 1)
            XCTAssertEqual(process, f.process)
            reasons.append(finish)
        }
        watch.start(f.process, minutes: 15, keepAwake: true)
        XCTAssertEqual(f.requests, [900])
        XCTAssertEqual(watch.deadline, f.now.addingTimeInterval(900))
        XCTAssertTrue(watch.keepingAwake)
        f.signals.first?(.verify)
        XCTAssertEqual(watch.active, f.process)
        f.now.addTimeInterval(1)
        f.status = .gone
        f.signals.first?(.exit)
        f.signals.first?(.deadline)
        watch.stop()
        XCTAssertEqual(reasons, [.exited])
        XCTAssertEqual(f.releases, 1)
        XCTAssertNil(watch.active)
        XCTAssertNil(watch.startedAt)
        XCTAssertNil(watch.deadline)
        XCTAssertFalse(watch.keepingAwake)
        XCTAssertEqual(watch.history.first?.endedAt, f.now)
    }

    @MainActor func testStartRejectsStalePIDAndPermissionFailureCanRetryWithoutAssertion() {
        let f = WatchFixture()
        let watch = f.makeWatch()
        let stale = WatchedProcess(pid: f.process.pid, name: f.process.name, started: f.process.started - 1)
        watch.start(stale, minutes: 1, keepAwake: true)
        watch.start(f.process, minutes: 0, keepAwake: true)
        XCTAssertTrue(f.requests.isEmpty)
        f.grantsAssertion = false
        watch.start(f.process, minutes: 1, keepAwake: true)
        XCTAssertNil(watch.active)
        XCTAssertNotNil(watch.message)
        XCTAssertTrue(f.signals.isEmpty)
        watch.start(f.process, minutes: 1, keepAwake: false)
        XCTAssertNil(watch.message)
        XCTAssertFalse(watch.keepingAwake)
        XCTAssertEqual(f.requests, [60])
        f.status = .running(stale)
        f.signals.last?(.verify)
        XCTAssertNil(watch.active)
        XCTAssertEqual(watch.history.first?.reason, .unavailable)
        XCTAssertEqual(f.releases, 0)
    }

    @MainActor func testCancelledSessionCannotCompleteTheNextOne() {
        let f = WatchFixture()
        let watch = f.makeWatch()
        watch.start(f.process, minutes: 5, keepAwake: true)
        watch.start(f.process, minutes: 10, keepAwake: true)
        XCTAssertEqual(f.requests, [300])
        watch.stop()
        XCTAssertEqual(f.releases, 1)
        XCTAssertTrue(watch.history.isEmpty)
        watch.start(f.process, minutes: 1, keepAwake: true)
        f.signals.first?(.exit)
        XCTAssertEqual(watch.active, f.process)
        f.status = .inaccessible
        f.signals.last?(.verify)
        XCTAssertNil(watch.active)
        XCTAssertEqual(watch.history.map(\.reason), [.unavailable])
        XCTAssertEqual(f.releases, 2)
    }

    @MainActor func testWakeClampsToDeadlineAndContinuousTimeoutSurvivesClockRollback() {
        let f = WatchFixture()
        let watch = f.makeWatch()
        watch.start(f.process, minutes: 1, keepAwake: true)
        let deadline = watch.deadline
        f.now.addTimeInterval(3600)
        f.signals.last?(.verify)
        XCTAssertEqual(watch.history.first?.reason, .timedOut)
        XCTAssertEqual(watch.history.first?.endedAt, deadline)
        for _ in 0..<13 {
            watch.start(f.process, minutes: 2, keepAwake: true)
            f.now.addTimeInterval(-10)
            f.signals.last?(.deadline)
        }
        XCTAssertEqual(watch.history.count, 12)
        XCTAssertEqual(Set(watch.history.map(\.id)).count, 12)
        XCTAssertTrue(watch.history.allSatisfy { $0.endedAt.timeIntervalSince($0.startedAt) == 120 })
        XCTAssertEqual(f.releases, 14)
    }

    @MainActor func testDiscardReleasesObservationAndAssertion() {
        let f = WatchFixture()
        var watch: RunWatch? = f.makeWatch()
        watch?.start(f.process, minutes: 1, keepAwake: true)
        watch = nil
        XCTAssertEqual(f.releases, 1)
        XCTAssertEqual(f.cancellations, 1)
    }

    @MainActor func testObservesExitOfOwnShortLivedChildWithoutSleepAssertion() async throws {
        XCTAssertNil(WatchedProcess.current(pid: getpid()))
        XCTAssertNil(WatchedProcess.current(pid: 1))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["0.5"]
        try child.run()
        let process = try XCTUnwrap(WatchedProcess.current(pid: child.processIdentifier))
        var system = RunWatch.System()
        system.acquire = { _ in
            XCTFail("Unexpected sleep assertion")
            return nil
        }
        let watch = RunWatch(system: system)
        let completed = expectation(description: "Dispatch process event")
        watch.onFinish = { original, reason in
            XCTAssertEqual(original.id, process.id)
            XCTAssertEqual(reason, .exited)
            completed.fulfill()
        }
        watch.start(process, minutes: 1, keepAwake: false)
        XCTAssertEqual(watch.active, process)
        await fulfillment(of: [completed], timeout: 4)
        XCTAssertNil(watch.active)
        XCTAssertEqual(watch.history.map(\.reason), [.exited])
    }
}
