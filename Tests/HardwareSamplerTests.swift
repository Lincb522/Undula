import Foundation
import XCTest

@testable import Qifu

final class HardwareSamplerTests: XCTestCase {
    private let idle = CPUTicks(user: 20, system: 30, idle: 40, nice: 10)
    private let drives: [UInt64: DriveBytes] = [
        1: DriveBytes(read: 40, write: 70), 3: DriveBytes(read: 0, write: 10),
    ]

    func testPerCoreLoadAndInternalDriveRates() {
        let start = HardwareCounters(time: 6, ticks: [idle, idle], drives: drives)
        let end = HardwareCounters(
            time: 8,
            ticks: [
                CPUTicks(user: 20, system: 30, idle: 240, nice: 10),
                CPUTicks(user: 90, system: 40, idle: 160, nice: 10),
            ],
            drives: [1: DriveBytes(read: 2_000_040, write: 6_000_070), 3: DriveBytes(read: 1_000_000, write: 10)])
        var result = HardwareReading()
        end.apply(since: start, to: &result)
        XCTAssertEqual(result.cores, [0, 40])
        XCTAssertEqual(result.readMB, 1.5)
        XCTAssertEqual(result.writeMB, 3)
    }

    func testMissingAndStaleSamplesDoNotPublishRates() {
        let start = HardwareCounters(time: 1, ticks: [idle], drives: drives)
        for when: TimeInterval in [0, 1, 32, .nan, .infinity] {
            var result = HardwareReading()
            HardwareCounters(
                time: when, ticks: [CPUTicks(user: 25, system: 30, idle: 40, nice: 10)],
                drives: drives
            )
            .apply(since: start, to: &result)
            XCTAssertTrue(result.cores.isEmpty)
            XCTAssertNil(result.readMB)
            XCTAssertNil(result.writeMB)
        }
        var initial = HardwareReading()
        start.apply(since: nil, to: &initial)
        XCTAssertNil(initial.readMB)
        XCTAssertTrue(initial.cores.isEmpty)
    }

    func testCounterDiscontinuitiesAreIndependent() {
        let start = HardwareCounters(time: 1, ticks: [idle], drives: drives)
        let busy = CPUTicks(user: 40, system: 30, idle: 40, nice: 10)
        for devices in [
            [UInt64(1): DriveBytes(read: 44, write: 80)],
            [1: DriveBytes(read: 39, write: 100), 3: DriveBytes(read: 0, write: 10)],
        ] {
            var result = HardwareReading()
            HardwareCounters(time: 2, ticks: [busy], drives: devices).apply(since: start, to: &result)
            XCTAssertEqual(result.cores, [100])
            XCTAssertNil(result.readMB)
            XCTAssertNil(result.writeMB)
        }
        for ticks in [[idle], [idle, busy]] {
            var result = HardwareReading()
            HardwareCounters(time: 2, ticks: ticks, drives: drives).apply(since: start, to: &result)
            XCTAssertEqual(result.readMB, 0)
            XCTAssertEqual(result.writeMB, 0)
            XCTAssertTrue(result.cores.isEmpty)
        }
    }

    func testStorageIdentityAndCapacityChecks() {
        func internalDisk(_ type: String, _ location: String = "Internal") -> Bool {
            HardwareSampler.isInternalStorage([
                "Physical Interconnect": type, "Physical Interconnect Location": location,
            ])
        }
        XCTAssertTrue(internalDisk("Apple Fabric"))
        XCTAssertFalse(internalDisk("Secure Digital"))
        XCTAssertFalse(internalDisk("Virtual Interface"))
        XCTAssertFalse(internalDisk("PCI-Express", "External"))
        XCTAssertFalse(HardwareSampler.isInternalStorage([:]))
        XCTAssertEqual(HardwareReading(diskTotalGB: 1_000, diskAvailableGB: 400).diskUsedGB, 600)
        XCTAssertNil(HardwareReading(diskTotalGB: 1_000, diskAvailableGB: 1_001).diskUsedGB)
        XCTAssertNil(HardwareReading(diskTotalGB: 1_000).diskUsedGB)
    }

    func testInvalidGPUReadingsRemainUnavailable() {
        XCTAssertEqual(HardwareSampler.percent(0), 0)
        XCTAssertEqual(HardwareSampler.percent(100), 100)
        XCTAssertEqual(HardwareSampler.percent(23.5), 23.5)
        for input: Any in [-1, 101, Double.nan, Double.infinity, "47", false] {
            XCTAssertNil(HardwareSampler.percent(input))
        }
        XCTAssertNil(HardwareSampler.percent(nil))
    }
}
