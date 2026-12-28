import Foundation
import IOKit.ps
import XCTest

@testable import Qifu

final class ChargeSensorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func sensor(
        charging: Bool = true, ac: Bool? = true, age: TimeInterval? = 0,
        instantaneous: NSNumber? = 1_250, average: NSNumber? = 1_000, external: Bool = true,
        registryCharging: Bool = true
    ) -> PowerReading {
        var reading = PowerReading()
        reading.hasBattery = true
        reading.isCharging = charging
        reading.externalPower = ac
        reading.adapterWatts = 68
        var values: [String: Any] = [
            "Voltage": 12_000.0, "IsCharging": registryCharging, "ExternalConnected": external,
            "PowerTelemetryData": ["SystemLoad": 35_000.0]
        ]
        values["InstantAmperage"] = instantaneous
        values["Amperage"] = average
        values["UpdateTime"] = age.map { now.timeIntervalSince1970 - $0 }
        reading.applySensors(at: now) { values[$0] }
        return reading
    }

    func testACIncludesPausedOrFullBattery() {
        for charging in [true, false] {
            XCTAssertEqual(PowerReading.connection(supply: kIOPMACPowerKey, source: kIOPSACPowerValue, charging: charging), true)
        }
        XCTAssertEqual(PowerReading.connection(supply: nil, source: kIOPSBatteryPowerValue, charging: false), false)
        XCTAssertEqual(PowerReading.connection(supply: kIOPMACPowerKey, source: nil, charging: false), true)
        XCTAssertNil(sensor(charging: false, registryCharging: false).chargingWatts)
    }

    func testUPSOfflineMissingAndConflictingSourcesRemainUnknown() {
        XCTAssertNil(PowerReading.connection(supply: kIOPMUPSPowerKey, source: nil, charging: false))
        XCTAssertNil(PowerReading.connection(supply: kIOPMUPSPowerKey, source: kIOPSACPowerValue, charging: true))
        XCTAssertNil(PowerReading.connection(supply: kIOPMACPowerKey, source: kIOPSOffLineValue, charging: false))
        XCTAssertNil(PowerReading.connection(supply: nil, source: nil, charging: true))
        XCTAssertNil(PowerReading.connection(supply: kIOPMACPowerKey, source: kIOPSBatteryPowerValue, charging: false))
        XCTAssertNil(PowerReading.connection(supply: kIOPMBatteryPowerKey, source: nil, charging: true))
        XCTAssertNil(PowerReading().externalPower)
    }

    func testBatteryInflowIsIndependentOfSystemAndAdapter() {
        let input = sensor()
        XCTAssertEqual(input.chargingWatts, 15)
        XCTAssertEqual(input.systemWatts, 35)
        XCTAssertEqual(input.adapterWatts, 68)
        XCTAssertNil(input.dischargeWatts)
        XCTAssertEqual(sensor(instantaneous: nil).chargingWatts, 12)
        XCTAssertNil(sensor(instantaneous: nil, average: nil).chargingWatts)
        XCTAssertNil(sensor(instantaneous: 0).chargingWatts)
        XCTAssertNil(sensor(instantaneous: -100).chargingWatts)
    }

    func testRejectStaleOrInconsistentSensors() {
        XCTAssertNil(sensor(age: nil).chargingWatts)
        XCTAssertNil(sensor(age: 151).chargingWatts)
        XCTAssertNil(sensor(age: -3).chargingWatts)
        XCTAssertNil(sensor(registryCharging: false).chargingWatts)
        XCTAssertNil(sensor(external: false).chargingWatts)
        XCTAssertNil(sensor(ac: nil).chargingWatts)
        XCTAssertNil(sensor(ac: false).chargingWatts)
    }

    func testCurrentDirectionAndEncoding() {
        let discharge: [NSNumber] = [-1000, NSNumber(value: UInt32(bitPattern: -1000)), NSNumber(value: UInt64(bitPattern: -1000))]
        for value in discharge {
            XCTAssertEqual(PowerReading.watts(millivolts: 12000, milliamps: value), 12)
            XCTAssertNil(PowerReading.watts(millivolts: 12000, milliamps: value, charging: true))
        }
        for value: NSNumber in [0, 30_001, 3.5, NSNumber(value: true), NSNumber(value: Double.nan)] {
            XCTAssertNil(PowerReading.watts(millivolts: 12000, milliamps: value, charging: true))
        }
        XCTAssertNil(PowerReading.watts(millivolts: .infinity, milliamps: 999, charging: true))
        XCTAssertNil(PowerReading.watts(millivolts: 30000, milliamps: 30000, charging: true))
    }
}
