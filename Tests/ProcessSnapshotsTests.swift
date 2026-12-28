import Darwin
import Foundation
import XCTest

@testable import Qifu

/// Keep the first read suspended without relying on timing or real process churn.
private actor PendingSnapshot {
    var calls = 0
    var result: CheckedContinuation<ProcessSnapshots.Frame, Never>?
    var waiter: CheckedContinuation<Void, Never>?

    func read(next: ProcessSnapshots.Frame) async -> ProcessSnapshots.Frame {
        calls += 1
        if calls > 1 { return next }
        return await withCheckedContinuation { continuation in
            result = continuation
            waiter?.resume()
            waiter = nil
        }
    }

    func waitForReader() async {
        if result != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func complete(_ value: ProcessSnapshots.Frame) {
        result?.resume(returning: value)
        result = nil
    }
}

private actor SnapshotSequence {
    var values: [ProcessSnapshots.Frame]
    init(_ values: [ProcessSnapshots.Frame]) { self.values = values }
    func next() throws -> ProcessSnapshots.Frame {
        guard !values.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        return values.removeFirst()
    }
}

final class ProcessSnapshotsTests: XCTestCase {
    typealias Frame = ProcessSnapshots.Frame
    typealias Reading = ProcessSnapshots.Reading

    private func process(_ pid: pid_t, at second: Int = 1) -> RunningID {
        RunningID(pid: pid, start: timeval(tv_sec: second, tv_usec: 0))
    }

    private func row(_ footprint: UInt64, written: UInt64 = 20, ticks: UInt64 = 1) -> Reading {
        Reading(name: "Example", bytes: footprint, written: written, startedTicks: ticks)
    }

    private func frame(_ values: [RunningID: Reading], uncertain: Set<pid_t> = [], at second: Double = 5) -> Frame {
        Frame(date: Date(timeIntervalSince1970: second), usedBytes: nil, readings: values, uncertain: uncertain)
    }

    func testSameInstanceTracksFootprintAndOnlyMonotonicWrites() throws {
        let a = process(10), b = process(11), c = process(12)
        let first = frame([a: row(70), b: row(50), c: row(90)])
        let last = frame([a: row(80, written: 25), b: row(50, written: 15), c: row(20)])
        let result = ProcessSnapshots.compare(first, last)
        XCTAssertEqual(result.map(\.id), [c, a, b])
        XCTAssertEqual(result.map(\.delta), [-70, 10, 0])
        XCTAssertEqual(result.map(\.writtenBytes), [0, 5, nil])
        XCTAssertTrue(result.allSatisfy { $0.kind == .existing })
    }

    func testPIDReuseDoesNotTransferMemoryOrWriteCounters() throws {
        let old = process(10), replacement = process(10, at: 9)
        let first = frame([old: row(20)])
        let last = frame([replacement: row(120, written: 88, ticks: 9)], at: 10)
        let rows = ProcessSnapshots.compare(first, last)
        XCTAssertEqual(rows.count, 2)
        let ended = try XCTUnwrap(rows.first { $0.kind == .ended })
        let started = try XCTUnwrap(rows.first { $0.kind == .started })
        XCTAssertEqual(ended.id, old)
        XCTAssertNil(ended.after)
        XCTAssertEqual(started.id, replacement)
        XCTAssertNil(started.before)
        XCTAssertTrue(rows.allSatisfy { $0.delta == nil && $0.writtenBytes == nil })
    }

    func testUnknownProcessesAndMismatchingStartTokensAreNotClassified() {
        let first = frame([process(10): row(10), process(11): row(11)], uncertain: [12])
        let second = frame([process(11): row(100, ticks: 2), process(12): row(12)], uncertain: [10])
        XCTAssertTrue(ProcessSnapshots.compare(first, second).isEmpty)
    }

    func testCounterOutOfRangeDoesNotOverflow() {
        let first = frame([process(10): row(1)])
        let last = frame([process(10): row(.max)])
        XCTAssertNil(ProcessSnapshots.compare(first, last).first?.delta)
        XCTAssertNil(ProcessSnapshots.compare(last, first).first?.delta)
    }

    @MainActor func testBaselineIsStableAndFailedResetIsNonDestructive() async {
        let a = process(10)
        let first = frame([a: row(10)])
        let second = frame([a: row(40)], at: 6)
        let third = frame([a: row(15)], at: 7)
        let sequence = SnapshotSequence([first, second, third, second])
        let model = ProcessSnapshots { try await sequence.next() }
        await model.sample()
        XCTAssertEqual(model.baseline?.date, first.date)
        XCTAssertEqual(model.latest?.date, first.date)
        XCTAssertEqual(model.changes.first?.delta, 0)
        await model.sample()
        XCTAssertEqual(model.changes.first?.delta, 30)
        await model.sample()
        XCTAssertEqual(model.changes.first?.delta, 5)
        await model.sample(reset: true)
        XCTAssertEqual(model.baseline?.date, second.date)
        XCTAssertEqual(model.changes.first?.delta, 0)
        await model.sample(reset: true)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.latest?.date, second.date)
        XCTAssertEqual(model.changes.first?.after, 40)
        model.clear()
        XCTAssertNil(model.baseline)
        XCTAssertNil(model.latest)
        XCTAssertNil(model.error)
        XCTAssertTrue(model.changes.isEmpty)
    }

    @MainActor func testClearInvalidatesLateResultsAndConcurrentReadsCoalesce() async {
        let pending = PendingSnapshot()
        let old = frame([process(10): row(15)])
        let fresh = frame([process(11): row(60)], at: 6)
        let model = ProcessSnapshots { await pending.read(next: fresh) }
        let request = Task { await model.sample() }
        await pending.waitForReader()
        XCTAssertTrue(model.loading)
        await model.sample()
        let requests = await pending.calls
        XCTAssertEqual(requests, 1)
        model.clear()
        await model.sample()
        await pending.complete(old)
        await request.value
        XCTAssertEqual(model.baseline?.date, fresh.date)
        XCTAssertEqual(model.changes.first?.after, 60)
        XCTAssertFalse(model.loading)
    }

    @MainActor func testCancelledReadDoesNotPublishOrReportFailure() async {
        let pending = PendingSnapshot()
        let unused = frame([process(10): row(15)])
        let model = ProcessSnapshots { await pending.read(next: unused) }
        let task = Task { await model.sample() }
        await pending.waitForReader()
        task.cancel()
        await pending.complete(unused)
        await task.value
        XCTAssertFalse(model.loading)
        XCTAssertNil(model.error)
        XCTAssertNil(model.latest)
        XCTAssertTrue(model.changes.isEmpty)
    }
}

extension ProcessSnapshotsTests {
    @MainActor func testSortingSearchAndLifecycleDoNotCountNewProcessesAsGrowth() {
        typealias Order = ProcessSnapshotPanel.Order
        let a = process(101), b = process(102), c = process(103), d = process(104)
        let before = frame([a: row(70), b: row(40), c: row(35)])
        let after = frame([a: row(60, written: 22), b: row(45, written: 80), d: row(90)])
        let changes = ProcessSnapshots.compare(before, after)
        XCTAssertEqual(Order.growth.filter(changes, query: "EXAMPLE").map(\.id), [b])
        XCTAssertEqual(Order.change.filter(changes, query: " 101 ").map(\.id), [a])
        XCTAssertEqual(Order.write.filter(changes, query: "").map(\.id), [b, a])
        XCTAssertEqual(Order.started.filter(changes, query: "").map(\.id), [d])
        XCTAssertEqual(Order.ended.filter(changes, query: "").map(\.id), [c])
        XCTAssertNil(ProcessSnapshotPanel.difference(nil, 123))
        XCTAssertEqual(ProcessSnapshotPanel.difference(100, 99), -1)
    }
}
