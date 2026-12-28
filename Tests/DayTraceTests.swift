import XCTest
@testable import Qifu

final class DayTraceTests: XCTestCase {
    private func t(_ x: Double) -> Date { Date(timeIntervalSinceReferenceDate: 123_456 + x) }
    func testBreaksAndCursor() throws {
        let data = [
            DayPoint(date: t(0), cpu: 65, warning: 1),
            DayPoint(date: t(4), cpu: 89, warning: 1),
            DayPoint(date: t(8), cpu: 90, beginsSampling: true, warning: 1),
            DayPoint(date: t(120), cpu: 13),
            DayPoint(date: t(125), cpu: 15)
        ]
        let plot = try XCTUnwrap(DayTrace(data))
        XCTAssertEqual(plot.cpu.columns.map(\.connected), [false, true, false, false, true])
        XCTAssertNil(plot.reading(t(5), points: data))
        XCTAssertNil(plot.reading(t(52), points: data))
        XCTAssertEqual(plot.reading(t(3), points: data)?.cpu, 89)
        XCTAssertEqual(plot.events.map(\.date), [t(0), t(8)])
        XCTAssertEqual(plot.seconds, 9)
        XCTAssertNil(DayTrace(data, range: t(20)...t(60)))
        XCTAssertEqual(DayTrace(data, range: t(0)...t(4))?.cpu.highest, 89)
    }

    func testFullDayPreservesPeakAndBoundsDrawingWork() throws {
        var data = [DayPoint]()
        for i in 0...86400 {
            data.append(DayPoint(date: t(Double(i)), cpu: i == 13559 ? 98 : 10,
                                 memoryGB: 10, battery: 80, downMB: 12, upMB: 6))
        }
        let plot = try XCTUnwrap(DayTrace(data))
        XCTAssertLessThanOrEqual(plot.cpu.columns.count, 651)
        XCTAssertEqual(plot.cpu.peak?.date, t(13559))
        XCTAssertEqual(plot.cpu.columns.map(\.high).max(), 98)
        XCTAssertEqual(plot.reading(t(13559), points: data)?.cpu, 98)
        XCTAssertEqual(DayTrace(data, span: 900, upload: true)?.network.highest, 6)
        XCTAssertEqual(DayTrace(data, span: 900)?.first?.date, t(85500))
    }

    @MainActor func testRestoreAndOptOutAreIsolated() async throws {
        let suite = "Undula.Trace." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let archive = DayArchive(directory: dir)
        let log = DayLog()
        log.connect(archive, defaults: store, now: t(0))
        log.add(DayPoint(date: t(0), cpu: 5))
        log.add(DayPoint(date: t(2), cpu: 7))
        log.pause(exiting: true)
        let resumed = DayLog()
        resumed.connect(archive, defaults: store, now: t(3))
        resumed.add(DayPoint(date: t(4), cpu: 31))
        for _ in 0..<100 where resumed.loading { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(resumed.points.map(\.cpu), [5, 7, 31])
        XCTAssertEqual(resumed.points.map(\.beginsSampling), [true, false, true])
        resumed.add(DayPoint(date: t(3), cpu: 9))
        XCTAssertEqual(resumed.points.map(\.cpu), [5, 7, 9])
        resumed.setEnabled(false)
        resumed.add(DayPoint(date: t(6), cpu: 95))
        XCTAssertTrue(resumed.points.isEmpty)
        let restored = await archive.read(now: t(7))
        XCTAssertTrue(restored.isEmpty)
        let next = DayLog()
        next.connect(archive, defaults: store)
        XCTAssertFalse(next.enabled)
    }
}
