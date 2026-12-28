import AppKit
import XCTest
@testable import Qifu

final class WriteTrackerTests: XCTestCase {
    private func frame(_ time: Double, _ values: [UInt64], token: UInt64 = 1) -> ProcessSnapshots.Frame {
        var readings = [RunningID: ProcessSnapshots.Reading]()
        for (index, written) in values.enumerated() {
            let id = RunningID(pid: Int32(4000 + index), start: timeval(tv_sec: 120, tv_usec: 1))
            readings[id] = .init(name: "worker-\(index)", bytes: 1, written: written, startedTicks: token)
        }
        return .init(date: Date(timeIntervalSinceReferenceDate: time), usedBytes: nil, readings: readings)
    }

    @MainActor func testAmountsPeaksAndSelectionUseActualIntervals() throws {
        let tracker = WriteTracker()
        tracker.ingest(frame(0, [1_000, 20, 0]))
        XCTAssertEqual(tracker.total, 0)
        XCTAssertTrue(tracker.buckets.isEmpty)
        tracker.ingest(frame(4, [1_800, 220, 0]))
        tracker.ingest(frame(10, [1_800, 1_720, 0]))
        XCTAssertEqual(tracker.total, 2_500)
        XCTAssertEqual(tracker.writers.map(\.bytes), [1_700, 800])
        let selected = try XCTUnwrap(tracker.writers.first)
        XCTAssertEqual(selected.id.pid, 4001)
        XCTAssertEqual(selected.peak, 250)
        XCTAssertEqual(selected.peakAt?.timeIntervalSinceReferenceDate, 10)
        XCTAssertEqual(tracker.peakAt?.timeIntervalSinceReferenceDate, 4)
        XCTAssertEqual(tracker.buckets.map { $0.value(for: selected.id) }, [50, 250])
        XCTAssertEqual(tracker.buckets.map { $0.value(for: nil) }, [250, 250])
        XCTAssertEqual(tracker.buckets.last?.value(for: tracker.writers.last?.id), 0)
    }

    @MainActor func testClockJumpsUnreadableProcessesAndReusedIdentifiersNeverBridge() {
        let tracker = WriteTracker()
        tracker.ingest(frame(0, [10]))
        tracker.ingest(frame(5, [20]))
        tracker.ingest(frame(80, [800]))
        XCTAssertNil(tracker.buckets.last?.rate)
        tracker.ingest(frame(78, [900]))
        tracker.ingest(frame(82, []))
        tracker.ingest(frame(87, [1_000]))
        tracker.ingest(frame(92, [3]))
        tracker.ingest(frame(97, [2_000], token: 2))
        XCTAssertNil(tracker.buckets.last?.rate)
        tracker.ingest(frame(102, [2_015], token: 2))
        XCTAssertEqual(tracker.total, 25)
        XCTAssertEqual(tracker.writers.map(\.bytes), [15, 10])
        XCTAssertEqual(tracker.writers.map(\.id.startedTicks), [2, 1])
        XCTAssertNil(tracker.buckets.last?.value(for: tracker.writers.last?.id))
    }

    @MainActor func testUpperBoundsAndTotalsAreIndependentOfVisibleRows() {
        let tracker = WriteTracker()
        for i in 0...65 {
            tracker.ingest(frame(Double(i * 5), [UInt64(i)]))
        }
        XCTAssertEqual(tracker.buckets.count, 60)
        XCTAssertEqual(tracker.total, 65)
        let size = WriteTracker.maxWriters + 10
        tracker.ingest(frame(330, Array(repeating: 0, count: size)))
        tracker.ingest(frame(335, Array(repeating: 1, count: size)))
        XCTAssertEqual(tracker.writers.count, WriteTracker.maxWriters)
        XCTAssertEqual(tracker.buckets.last?.rates.count, WriteTracker.maxWriters)
        XCTAssertTrue(tracker.clipped)
        XCTAssertEqual(tracker.total, 65 + UInt64(size))
        tracker.ingest(frame(340, [.max, .max]))
        XCTAssertEqual(tracker.total, UInt64.max)
    }

    @MainActor func testStoppedResultsSurviveAutomaticStartUntilExplicitClear() {
        let tracker = WriteTracker()
        tracker.ingest(frame(0, [0]))
        tracker.ingest(frame(5, [128]))
        tracker.stop()
        XCTAssertFalse(tracker.canAutoStart)
        tracker.start()
        XCTAssertFalse(tracker.isRunning)
        XCTAssertEqual(tracker.total, 128)
        tracker.clear()
        XCTAssertTrue(tracker.canAutoStart)
        XCTAssertTrue(tracker.writers.isEmpty)
        XCTAssertTrue(tracker.buckets.isEmpty)
        XCTAssertNil(tracker.startedAt)
        XCTAssertNil(tracker.peakAt)
        XCTAssertEqual(tracker.total, 0)
    }

    @MainActor func testSleepForcesNewBaselineEvenForShortInterval() async throws {
        let center = NotificationCenter()
        let first = frame(0, [250])
        let tracker = WriteTracker(center: center, read: { first })
        tracker.start()
        defer { tracker.stop() }
        for _ in 0..<200 where tracker.sampledAt == nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNotNil(tracker.sampledAt)
        XCTAssertTrue(tracker.isRunning)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        tracker.ingest(frame(5, [500]))
        XCTAssertEqual(tracker.total, 0)
        tracker.ingest(frame(10, [600]))
        XCTAssertEqual(tracker.total, 100)
        tracker.clear()
        XCTAssertFalse(tracker.isRunning)
        XCTAssertTrue(tracker.canAutoStart)
    }
}
