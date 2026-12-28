import Foundation
import IOKit

struct FanReading: Equatable, Identifiable, Sendable {
    let id: Int
    let rpm: Int?
    let target: Int?
    let minimum: Int?
    let maximum: Int?
    let source: Source

    enum Source: String, Sendable {
        case system = "系统自动"
        case manual = "手动控制"
        case unknown = "模式未知"

        init(rawMode: Int?) {
            switch rawMode {
            case 0, 3: self = .system
            case 1: self = .manual
            default: self = .unknown
            }
        }
    }

}

enum FanProbe: Equatable, Sendable {
    case reading, unavailable, fanless
    case available([FanReading])

    var fans: [FanReading] {
        if case .available(let fans) = self { return fans }
        return []
    }
}

/// Best-effort telemetry on Apple silicon. The AppleSMC message format is
/// undocumented by Apple. Permit only metadata and value reads for fan and thermal keys.
/// Fail closed on unsupported formats or if the user client refuses access.
enum FanSensor {
    private enum Operation: UInt8 {
        case metadata = 9, read = 5
    }

    // AppleSMC user client wire offsets, including alignment padding.
    private enum Packet {
        static let size = 80
        static let key = 0, length = 28, type = 32, result = 40, command = 42, value = 48
    }

    static func thermalValues(_ keys: [String]) -> [String: Int] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return [:] }
        defer { IOServiceClose(connection) }
        var values = [String: Int]()
        for key in keys where key.hasPrefix("T") {
            if let c = number(key, from: connection), (1...115).contains(c) { values[key] = c }
        }
        return values
    }

    static func read() -> FanProbe {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return .unavailable }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return .unavailable }
        defer { IOServiceClose(connection) }
        func get(_ key: String) -> Int? { number(key, from: connection) }

        guard let count = get("FNum"), (0...10).contains(count) else { return .unavailable }
        guard count > 0 else { return .fanless }
        let items = (0..<count)
            .map { id in
                let prefix = "F\(id)"
                return FanReading(
                    id: id, rpm: get(prefix + "Ac"), target: get(prefix + "Tg"),
                    minimum: get(prefix + "Mn"), maximum: get(prefix + "Mx"),
                    // Follow the daemon's preference on machines exposing both forms.
                    source: .init(rawMode: get(prefix + "md") ?? get(prefix + "Md"))
                )
            }
        return .available(items)
    }

    private static func number(_ key: String, from connection: io_connect_t) -> Int? {
        guard key.utf8.count == 4 else { return nil }
        func query(_ operation: Operation, length: UInt8 = 0) -> [UInt8]? {
            var input = [UInt8](repeating: 0, count: Packet.size)
            input.replaceSubrange(Packet.key..<(Packet.key + 4), with: key.utf8.reversed())
            input[Packet.command] = operation.rawValue
            input[Packet.length] = length
            var output = [UInt8](repeating: 0, count: Packet.size)
            var bytes = Packet.size
            let result = input.withUnsafeBytes { request in
                output.withUnsafeMutableBytes { response in
                    IOConnectCallStructMethod(
                        connection, 2, request.baseAddress, request.count, response.baseAddress, &bytes)
                }
            }
            guard result == KERN_SUCCESS, bytes == Packet.size, output[Packet.result] == 0 else { return nil }
            return output
        }
        guard let metadata = query(.metadata) else { return nil }
        let length = metadata.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: Packet.length, as: UInt32.self) }
        guard (1...4).contains(length), let raw = query(.read, length: UInt8(length)) else { return nil }
        let type = String(decoding: metadata[Packet.type..<(Packet.type + 4)].reversed(), as: UTF8.self)
        let value = Array(raw[Packet.value..<(Packet.value + Int(length))])
        if key.hasPrefix("T") {
            if type == "sp78", value.count == 2 { return Int(Int8(bitPattern: value[0])) }
            guard type == "flt " else { return nil }
        }
        return decode(type: type, bytes: value)
    }

    static func decode(type: String, bytes: [UInt8]) -> Int? {
        let value: Double
        switch (type, bytes.count) {
        case ("ui8 ", 1): value = Double(bytes[0])
        case ("ui16", 2): value = Double(Int(bytes[0]) * 256 + Int(bytes[1]))
        case ("fpe2", 2): value = Double(Int(bytes[0]) * 256 + Int(bytes[1])) / 4
        case ("flt ", 4):
            value = Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        default: return nil
        }
        guard value.isFinite, (0...30000).contains(value) else { return nil }
        return Int(value.rounded())
    }
}
