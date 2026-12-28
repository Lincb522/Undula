import Foundation
import XCTest

@testable import Qifu

final class MonitorTests: XCTestCase {
    private func point(_ t: TimeInterval, cpu: Double? = 23, watts: Double? = 18, pressure: String = "正常")
        -> MachineSample
    {
        var power = PowerReading()
        power.systemWatts = watts
        return MachineSample(
            date: Date(timeIntervalSinceReferenceDate: t), cpu: cpu, systemCPU: 5, memoryGB: 10, totalGB: 16,
            pressure: pressure, downMB: 1, upMB: 0.5, networkName: "en0", battery: 80, powerWatts: nil,
            powerState: "外接电源", availableDiskGB: 250, thermal: "正常", powerDetails: power)
    }
    func testCPUOverflowAndBaseline() throws {
        let before = CPUTicks(user: UInt32.max, system: 1, idle: 10, nice: 2)
        let after = CPUTicks(user: 1, system: 2, idle: 17, nice: 2)
        XCTAssertNil(after.usage(since: nil))
        XCTAssertNil(before.usage(since: before))
        let u = try XCTUnwrap(after.usage(since: before))
        XCTAssertEqual(u.busy, 30, accuracy: 0.001)
        XCTAssertEqual(u.system, 10, accuracy: 0.001)
    }
    func testNetworkRequiresSameInterfacesAndMonotonicCounters() throws {
        let first = NetworkCounters(interfaces: ["en0": .init(received: 5, sent: 8)])
        let other = NetworkCounters(interfaces: ["en1": .init(received: 5, sent: 8)])
        let sample = NetworkCounters(interfaces: ["en0": .init(received: 3_000_005, sent: 2_000_008)])
        let rate = try XCTUnwrap(sample.rates(since: first, seconds: 2))
        XCTAssertEqual(rate.down, 1.5)
        XCTAssertEqual(rate.up, 1)
        XCTAssertNil(sample.rates(since: other, seconds: 1))
        XCTAssertNil(first.rates(since: sample, seconds: 1))
    }
    func testPowerConversionAndGaps() {
        XCTAssertEqual(PowerReading.watts(millivolts: 12000, milliamps: -1000), 12)
        XCTAssertEqual(
            PowerReading.watts(millivolts: 12000, milliamps: NSNumber(value: UInt32(bitPattern: -1000))), 12)
        XCTAssertNil(PowerReading.watts(millivolts: 12000, milliamps: 500))
        let readings = [point(0), point(5), point(50), point(55, watts: nil), point(60)]
        let trace = PowerTrace(history: readings, metric: .system, end: readings.last!.date, minutes: 1)
        XCTAssertEqual(trace.duration, 5)
        XCTAssertEqual(trace.energyWh ?? 0, 18 * 5 / 3600.0, accuracy: 0.00001)
        XCTAssertEqual(trace.average, 18)
    }
    func testHistoryWindowAndEmptyPoints() {
        let warming = Series(.cpu, history: [point(1, cpu: nil), point(2, cpu: 20)], limit: 60)
        XCTAssertNil(warming.nearest(0.6))
        XCTAssertNil(warming.nearest(0.91))
        XCTAssertEqual(warming.nearest(1)?.cpu, 20)
        let series = Series(
            .cpu, history: [point(0, cpu: 100), point(10, cpu: 40), point(66, cpu: nil), point(70, cpu: 30)],
            limit: 60)
        XCTAssertEqual(series.entries.count, 3)
        XCTAssertEqual(series.mean, 35)
        XCTAssertEqual(series.maximum, 40)
        XCTAssertNil(series.nearest(0.45))
        XCTAssertEqual(series.nearest(1)?.cpu, 30)
        let empty = Series(.cpu, history: [], limit: 60)
        XCTAssertNil(empty.nearest(1))
        XCTAssertNil(empty.mean)
    }
    func testRecordingEnergySkipsMissingSamplesAndStopsAtSleep() throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var r = PerformanceRecord(start: start, deadline: start.addingTimeInterval(300))
        r.add(point(0, watts: 18))
        r.add(point(5, watts: 24))
        r.add(point(7, watts: nil))
        r.add(point(10, watts: 44))
        var resumed = point(15, watts: 36)
        resumed.beginsSampling = true
        r.add(resumed)
        r.add(point(16, watts: 12))
        r.add(point(100, watts: 30))
        let stats = try XCTUnwrap(r.systemEnergy)
        XCTAssertEqual(stats.seconds, 6)
        XCTAssertEqual(try XCTUnwrap(stats.wh), 126 / 3600.0, accuracy: 0.000001)
        XCTAssertNil(r.batteryEnergy?.wh)
    }
    @MainActor func testTimedRecordingEndsAtDeadlineAndPersistsSummary() throws {
        let id = "QifuTests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { prefs.removePersistentDomain(forName: id) }
        let r = Recorder(defaults: prefs)
        let d = Date(timeIntervalSinceReferenceDate: 0)
        r.begin(minutes: 5, live: false, now: d)
        r.ingest(point(5, cpu: 65, pressure: "警告"))
        r.ingest(point(20, cpu: 28))
        XCTAssertEqual(r.remaining, "04:40")
        r.ingest(point(305, cpu: 99))
        XCTAssertNil(r.active)
        let loaded = Recorder(defaults: prefs)
        XCTAssertEqual(loaded.recent.count, 1)
        XCTAssertEqual(loaded.recent[0].cpu, 65)
        XCTAssertEqual(loaded.recent[0].pressure, "警告")
        XCTAssertEqual(loaded.recent[0].samples, 2)
        XCTAssertEqual(loaded.recent[0].finish, d.addingTimeInterval(300))
        loaded.removeHistory()
        XCTAssertTrue(Recorder(defaults: prefs).recent.isEmpty)
    }
    func testLogNameAndManifestValidation() {
        let dir = URL(fileURLWithPath: "/tmp/fixture")
        let valid: [String: Any] = [
            "fileName": "Sample.xcactivitylog", "timeStartedRecording": 1.0, "timeStoppedRecording": 4.0,
            "primaryObservable": ["highLevelStatus": "S"],
        ]
        let record = BuildHistory.parse(valid, directory: dir, testing: false)
        XCTAssertEqual(record?.duration, 3)
        XCTAssertEqual(record?.status, "成功")
        var bad = valid
        bad["fileName"] = "../Danger.xcactivitylog"
        XCTAssertNil(BuildHistory.parse(bad, directory: dir, testing: false))
    }
    func testFanRangeUsesMostDemandingFanAndRefusesUnknownMode() {
        func fan(_ id: Int, _ target: Int, _ top: Int, _ mode: FanReading.Source) -> FanReading {
            .init(id: id, rpm: 2800, target: target, minimum: 2000, maximum: top, source: mode)
        }
        let normal = fan(0, 3200, 6500, .system)
        let group = FanProbe.available([normal, fan(1, 3500, 5800, .system)])
        XCTAssertEqual(group.selectable, 3500...5800)
        XCTAssertNil(FanProbe.available([normal, fan(1, 0, 5800, .unknown)]).selectable)
        XCTAssertNil(FanProbe.available([fan(1, 0, 5800, .manual)]).selectable)
        XCTAssertFalse(group.tracking(3500))
    }
}
