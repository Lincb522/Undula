import Foundation
import XCTest

@testable import Qifu

final class RecordCompareTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private func record(label: String = "测试") -> PerformanceRecord {
        PerformanceRecord(start: start, deadline: start.addingTimeInterval(300), label: label)
    }

    private func point(at t: Double, cpu: Double? = 25, rate: Double? = 5, reset: Bool = false) -> MachineSample {
        var s = MachineSample(
            date: start.addingTimeInterval(t), cpu: cpu, systemCPU: 4, memoryGB: 12, totalGB: 24,
            pressure: "正常", downMB: rate, upMB: nil, networkName: "test",
            battery: 80, powerWatts: nil, powerState: "外接电源", availableDiskGB: 300, thermal: "正常")
        s.hardware = HardwareReading(gpuPercent: 70, readMB: rate, writeMB: 0)
        s.sensors.cpu = [65, 0, 70, 200]
        s.beginsSampling = reset
        return s
    }

    func testOldRecordPreservesOriginalDataAndMissingMetrics() throws {
        let json = """
            {"id":"7C2D4CBA-BB80-4DA1-9316-219C38E8EC05","start":0,"deadline":300,
            "finish":300,"cpu":62.2,"ram":10.5,"pressure":"正常","samples":120}
            """
        let r = try JSONDecoder().decode(PerformanceRecord.self, from: Data(json.utf8))
        XCTAssertEqual(ComparisonField.cpu.value(r), 62.2)
        XCTAssertEqual(ComparisonField.memory.value(r), 10.5)
        XCTAssertNil(r.label)
        XCTAssertNil(ComparisonField.meanCPU.value(r))
        XCTAssertNil(ComparisonField.read.value(r))
        XCTAssertEqual(ComparisonField.gpu.text(nil), "—")
    }

    func testCounterIntervalsAndGaps() throws {
        var r = record()
        r.add(point(at: -1))
        r.add(point(at: 0, cpu: 0, rate: 400))
        r.add(point(at: 2, cpu: 100, rate: 3))
        r.add(point(at: 4, cpu: 120, rate: 30, reset: true))
        r.add(point(at: 5, cpu: .nan, rate: nil))
        r.add(point(at: 6, cpu: nil, rate: 2))
        r.add(point(at: 35, cpu: nil))
        r.add(point(at: 301))
        let m = try XCTUnwrap(r.metrics)
        XCTAssertEqual(r.samples, 6)
        XCTAssertEqual(m.cpuSamples, 2)
        XCTAssertEqual(m.cpuMean, 50)
        XCTAssertEqual(r.cpu, 100)
        XCTAssertEqual(m.hottestCPU, 70)
        XCTAssertEqual(m.gpuPeak, 70)
        XCTAssertEqual(m.downloaded.total, 8)
        XCTAssertEqual(m.diskRead.seconds, 3)
        XCTAssertEqual(m.diskWritten.total, 0)
        XCTAssertNil(m.uploaded.total)
        XCTAssertEqual(ComparisonField.meanCPU.text(-1.2, change: true), "−1.2 个百分点")
        XCTAssertEqual(ComparisonField.up.text(0, change: true), "持平")
    }

    func testElectricityNeverComparesDischargeToSystem() throws {
        var r = record()
        var a = point(at: 0)
        var b = point(at: 4)
        a.powerDetails.systemWatts = 36
        b.powerDetails.systemWatts = 28
        r.add(a)
        r.add(b)
        XCTAssertEqual(ComparisonField.systemWh.value(r), 0.04)
        XCTAssertEqual(ComparisonField.systemW.value(r), 36)
        XCTAssertNil(ComparisonField.batteryW.value(r))
        XCTAssertNil(ComparisonField.batteryWh.value(r))
    }

    func testSelectionFallsBackAfterDeletion() throws {
        let a = record()
        let b = record()
        let c = record()
        let pair = try XCTUnwrap(RecordSelection().resolved(in: [b, a]))
        XCTAssertEqual(pair.0.id, a.id)
        XCTAssertEqual(pair.1.id, b.id)
        let selected = RecordSelection(a: b.id, b: a.id)
        let swapped = try XCTUnwrap(selected.resolved(in: [b, a]))
        XCTAssertEqual(swapped.0.id, b.id)
        XCTAssertEqual(swapped.1.id, a.id)
        let replaced = try XCTUnwrap(selected.resolved(in: [b, c]))
        XCTAssertEqual(replaced.0.id, b.id)
        XCTAssertEqual(replaced.1.id, c.id)
        XCTAssertNil(selected.resolved(in: [a]))
    }

    @MainActor func testRetrospectiveValidationPersistenceAndLimit() throws {
        let name = "QifuTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = Recorder(defaults: defaults)
        store.begin(minutes: 5, live: false, now: start)
        var r = record()
        r.add(point(at: 0))
        r.finish = start.addingTimeInterval(3)
        XCTAssertFalse(store.saveRetrospective(r))
        r.add(point(at: 3))
        for finish in [nil, start, start.addingTimeInterval(-1), start.addingTimeInterval(301)] {
            r.finish = finish
            XCTAssertFalse(store.saveRetrospective(r))
        }
        r.finish = start.addingTimeInterval(3)
        for i in 0...30 {
            r.id = UUID()
            r.label = "测试 \(i)"
            XCTAssertTrue(store.saveRetrospective(r))
            XCTAssertFalse(store.saveRetrospective(r))
        }
        XCTAssertNotNil(store.active)
        let loaded = Recorder(defaults: defaults)
        XCTAssertEqual(loaded.recent.count, 30)
        XCTAssertEqual(loaded.recent.first?.label, "测试 30")
        XCTAssertEqual(loaded.recent.last?.label, "测试 1")
        XCTAssertEqual(loaded.recent.first?.metrics?.downloaded.total, 15)
    }
}
