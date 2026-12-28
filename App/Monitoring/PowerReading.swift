import Foundation
import IOKit.ps

struct PowerReading: Sendable {
    var hasBattery = false
    var onBattery = false
    var isCharging = false
    var percentage: Double?
    var state = "未知"
    var minutesRemaining: Int?
    var cycleCount: Int?
    var dischargeWatts: Double?
    var systemWatts: Double?
    var measuredAt: Date?
    var chargingWatts: Double?
    var adapterWatts: Int?
    /// True for AC, including fully charged or paused. Missing for an indeterminate source.
    var externalPower: Bool?

    static func read(at date: Date) -> Self {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [AnyObject]
        else { return Self() }

        let supply = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        var reading = Self()
        if supply == kIOPMACPowerKey { reading.state = "外接电源" }
        if supply == kIOPMUPSPowerKey { reading.state = "UPS 供电" }

        for source in sources {
            guard let data = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                data[kIOPSIsPresentKey] as? Bool != false
            else { continue }

            reading.hasBattery = true
            let charging = data[kIOPSIsChargingKey] as? Bool == true
            reading.externalPower = connection(
                supply: supply, source: data[kIOPSPowerSourceStateKey] as? String, charging: charging)
            reading.isCharging = charging && reading.externalPower == true
            reading.onBattery = reading.externalPower == false
            if reading.externalPower == true,
               let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
               let watts = adapter[kIOPSPowerAdapterWattsKey] as? Int, (1...500).contains(watts) {
                reading.adapterWatts = watts
            }
            if let current = data[kIOPSCurrentCapacityKey] as? Double,
                let full = data[kIOPSMaxCapacityKey] as? Double,
                full > 0, (0...full).contains(current)
            {
                reading.percentage = 100 * current / full
            }
            if reading.onBattery {
                reading.state = "电池供电"
            } else if reading.isCharging {
                reading.state = "正在充电"
            } else if reading.externalPower == true {
                reading.state = reading.percentage == 100 ? "已充满" : "外接电源"
            } else if supply != kIOPMUPSPowerKey {
                reading.state = "未知"
            }
            if reading.onBattery || reading.isCharging {
                let key = reading.onBattery ? kIOPSTimeToEmptyKey : kIOPSTimeToFullChargeKey
                if let minutes = data[key] as? Int, minutes > 0, minutes < 65535 {
                    reading.minutesRemaining = minutes
                }
            }
            reading.readSensors(at: date)
            break
        }
        return reading
    }

    static func connection(supply: String?, source: String?, charging: Bool) -> Bool? {
        // During a transition the system and the battery can disagree for one read.
        if let supply, let source, supply != source { return nil }
        switch source ?? supply {
        case kIOPSACPowerValue: return true
        case kIOPSBatteryPowerValue where !charging: return false
        default: return nil
        }
    }

    // Optional, model-dependent IORegistry readings. These keys aren't guaranteed by
    // IOPowerSources. Never use adapter input or rated charger wattage as consumption.
    private mutating func readSensors(at date: Date) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        applySensors(at: date) { key in
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
    }

    mutating func applySensors(at date: Date, property: (String) -> Any?) {
        if let cycles = property("CycleCount") as? Int, cycles >= 0 { cycleCount = cycles }
        if let timestamp = property("UpdateTime") as? Double {
            let sensorDate = Date(timeIntervalSince1970: timestamp)
            // Some machines publish at one-minute intervals. Drop genuinely stale
            // data after sleep instead of replaying it under a new timestamp.
            guard (-2...150).contains(date.timeIntervalSince(sensorDate)) else { return }
            measuredAt = sensorDate
        }
        if let charging = property("IsCharging") as? Bool, charging != isCharging { return }
        if let telemetry = property("PowerTelemetryData") as? [String: Any],
            let milliwatts = telemetry["SystemLoad"] as? Double,
            milliwatts > 0, milliwatts < 500_000
        {
            systemWatts = milliwatts / 1_000
        }
        if isCharging && externalPower == true {
            // Instantaneous zero or discharge wins over a positive historical average.
            guard measuredAt != nil, property("ExternalConnected") as? Bool != false,
                let voltage = property("Voltage") as? Double,
                let current = (property("InstantAmperage") ?? property("Amperage")) as? NSNumber
            else { return }
            chargingWatts = Self.watts(millivolts: voltage, milliamps: current, charging: true)
            return
        }
        guard onBattery, let voltage = property("Voltage") as? Double else { return }
        for key in ["InstantAmperage", "Amperage"] {
            guard let number = property(key) as? NSNumber else { continue }
            dischargeWatts = Self.watts(millivolts: voltage, milliamps: number)
            if dischargeWatts != nil { break }
        }
    }

    static func watts(millivolts: Double, milliamps: NSNumber, charging: Bool = false) -> Double? {
        guard CFGetTypeID(milliamps) != CFBooleanGetTypeID(),
              milliamps.doubleValue.isFinite, milliamps.doubleValue.rounded() == milliamps.doubleValue else { return nil }
        // Apple Silicon may encode negative discharge current as an unsigned
        // two's-complement integer. Some older drivers publish a 32-bit value.
        let bits = milliamps.uint64Value
        let current =
            bits > UInt64(Int32.max) && bits <= UInt64(UInt32.max)
            ? Int64(Int32(bitPattern: UInt32(bits))) : Int64(bitPattern: bits)
        guard (3_000...30_000).contains(millivolts),
              charging ? (1...30_000).contains(current) : (-30_000 ... -1).contains(current) else { return nil }
        let watts = abs(Double(current)) * millivolts / 1_000_000
        return watts < 500 ? watts : nil
    }
}
