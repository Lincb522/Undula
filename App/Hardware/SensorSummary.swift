import Foundation
import IOKit

struct SensorSummary: Sendable {
    var cpu: [Int] = []
    var gpu: [Int] = []
    var battery: [Int] = []
    var rpm: [Int] = []
    var batteryVolts: Double?
    var fanless = false

    var cpuMean: Double? { Self.mean(cpu) }
    var gpuMean: Double? { Self.mean(gpu) }
    var batteryMean: Double? { Self.mean(battery) }

    static func mean(_ values: [Int]) -> Double? {
        let valid = values.filter { (1...115).contains($0) }
        return valid.isEmpty ? nil : Double(valid.reduce(0, +)) / Double(valid.count)
    }

    // Model-specific read-only thermal zones. They are not physical CPU identifiers.
    private static let zones: [String] = {
        var name = [CChar](repeating: 0, count: 128)
        var len = name.count
        guard sysctlbyname("machdep.cpu.brand_string", &name, &len, nil, 0) == 0 else { return [] }
        let brand = String(cString: name)
        let suffixes: [String: String]
        switch true {
        case brand.contains("Apple M5"): suffixes = ["Tp0": "048CGKORUXadgjmpuy", "Tg0": "UXdgj", "Tg1": "Ycg"]
        case brand.contains("Apple M4"): suffixes = ["Te0": "59HS", "Tp0": "159DVYbe", "Tg0": "KLdejk"]
        case brand.contains("Apple M3"):
            suffixes = ["Te0": "5LPS", "Tf0": "49ABDE", "Tf4": "49ABDE", "Tf1": "489A", "Tf2": "489A"]
        case brand.contains("Apple M2"): suffixes = ["Tp1": "htpl", "Tp0": "159DXbfj", "Tg0": "fj"]
        case brand.contains("Apple M1"): suffixes = ["Tp0": "159DHLPTXb", "Tg0": "5DLT"]
        default: suffixes = [:]
        }
        return suffixes.flatMap { entry in entry.value.map { entry.key + String($0) } }
    }()

    static func read() -> Self {
        var data = Self()
        let values = FanSensor.thermalValues(zones + ["TB1T", "TB2T"])
        for (key, value) in values {
            switch key.prefix(3) {
            case "Tf0", "Tf4": data.cpu.append(value)
            case "Tf1", "Tf2": data.gpu.append(value)
            default:
                switch key.prefix(2) {
                case "Tp", "Te": data.cpu.append(value)
                case "Tg": data.gpu.append(value)
                case "TB": data.battery.append(value)
                default: break
                }
            }
        }
        let fans = FanSensor.read()
        data.rpm = fans.fans.compactMap(\.rpm)
        data.fanless = fans == .fanless
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let raw = IORegistryEntryCreateCFProperty(service, "Voltage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Double, (3000...30000).contains(raw)
            {
                data.batteryVolts = raw / 1000
            }
        }
        return data
    }
}
