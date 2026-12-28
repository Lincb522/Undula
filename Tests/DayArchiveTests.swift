import Foundation
import XCTest

@testable import Qifu

final class DayArchiveTests: XCTestCase {
    private func location() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("Telemetry")
    }

    private func date(_ seconds: Double) -> Date {
        Date(timeIntervalSinceReferenceDate: 810_000_000 + seconds)
    }

    private func point(_ seconds: Double) -> DayPoint {
        DayPoint(date: date(seconds), cpu: 47.25, memoryGB: 18.125, battery: 74,
                 onBattery: true, powerWatts: 16.2, systemWatts: 17.85,
                 downMB: 2.34567, upMB: 0, warning: 2)
    }

    private func pages(_ directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "und1" }
    }

    func testRoundTripAcrossFilesAndRelaunchPreservesZerosAndMissingSensors() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        var start = point(-0.25)
        start.beginsSampling = true
        let middle = point(0.75)
        let end = DayPoint(date: date(1.75), beginsSampling: true)
        archive.append([start, middle])
        archive.append([end])
        archive.flush()
        let reopened = DayArchive(directory: directory)
        let rows = await reopened.read(now: date(2))
        XCTAssertEqual(rows, [start, middle, end])
        let files = try pages(directory)
        XCTAssertEqual(files.count, 2)
        for item in [directory] + files {
            let attributes = try FileManager.default.attributesOfItem(atPath: item.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, item == directory ? 0o700 : 0o600)
        }
        XCTAssertFalse(archive.hasError)
        XCTAssertFalse(reopened.hasError)
    }

    func testRollingWindowTrimsBothPartialFilesAndDoesNotResurrectFutureData() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        archive.append([point(-1000), point(1), point(3), point(5)])
        archive.append([point(86402), point(86403)])
        let rows = await archive.read(now: date(86402))
        XCTAssertEqual(rows.map(\.date), [date(3), date(5), date(86402)])
        XCTAssertEqual(rows.map(\.beginsSampling), [true, false, true])
        let reopened = DayArchive(directory: directory)
        let later = await reopened.read(now: date(86404))
        XCTAssertEqual(later.map(\.date), [date(5), date(86402)])
        let expired = await reopened.read(now: date(200000))
        XCTAssertTrue(expired.isEmpty)
        XCTAssertTrue(try pages(directory).isEmpty)
    }

    func testRewindReplacesSuffixAndMarksRunBeforeAndWithinBatch() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        archive.append([point(1), point(3), point(4), point(1000)])
        archive.append([point(2), point(5), point(6), point(4), point(7)])
        let rows = await archive.read(now: date(2000))
        XCTAssertEqual(rows.map(\.date), [date(1), date(2), date(4), date(7)])
        XCTAssertEqual(rows.map(\.beginsSampling), [true, true, true, false])
        XCTAssertEqual(try pages(directory).count, 1)
    }

    func testDamagedAndTruncatedRecordsAreSkippedWithoutBridging() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        archive.append([point(896), point(897), point(898), point(899), point(900)])
        archive.flush()
        let file = try XCTUnwrap(try pages(directory).first {
            (try? Data(contentsOf: $0).count) == 4 * 72
        })
        var data = try Data(contentsOf: file)
        data[72 + 8] ^= 1
        data.removeLast(3)
        try data.write(to: file)
        let rows = await archive.read(now: date(905))
        XCTAssertEqual(rows.map(\.date), [date(896), date(898), date(900)])
        XCTAssertEqual(rows.map(\.beginsSampling), [true, true, true])
    }

    func testInvalidMetricsAndDiskFailureCanRecover() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        try Data([42]).write(to: directory)
        archive.append([point(0)])
        archive.flush()
        XCTAssertTrue(archive.hasError)
        XCTAssertEqual(try Data(contentsOf: directory), Data([42]))
        try FileManager.default.removeItem(at: directory)
        var invalid = point(2)
        invalid.cpu = .nan
        archive.append([point(1), invalid, point(3), DayPoint(date: date(4), battery: 101), point(5)])
        let rows = await archive.read(now: date(6))
        XCTAssertFalse(archive.hasError)
        XCTAssertEqual(rows.map(\.date), [date(1), date(3), date(5)])
        XCTAssertTrue(rows.allSatisfy(\.beginsSampling))
    }

    func testClearWaitsForPriorWritesAndLeavesUnrelatedFilesIntact() async throws {
        let directory = try location()
        let archive = DayArchive(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let unrelated = directory.appendingPathComponent("keep.txt")
        try Data([1]).write(to: unrelated)
        for minute in 0..<30 {
            archive.append([point(Double(minute) * 60)])
        }
        archive.clear()
        let empty = await archive.read(now: date(1800))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([1]))
        archive.append([point(1801)])
        let rows = await archive.read(now: date(1801))
        XCTAssertEqual(rows.map(\.date), [date(1801)])
    }
}
