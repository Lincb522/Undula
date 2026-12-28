import Foundation
import IOKit

/// A transient IORegistry handle ID distinguishes connected accessories within this boot.
/// Names are generic HID usage classes. No user-assigned device names or persistent IDs.
struct AccessoryBattery: Identifiable, Sendable {
    let id: UInt64
    let name: String
    let percent: Int

    static func read() -> [Self] {
        // Only already attached services which publish a battery reading. No device discovery or opening.
        let query = [kIOProviderClassKey: "IOService", kIOPropertyExistsMatchKey: "BatteryPercent"] as CFDictionary
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, query, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var rows = [Self]()
        while !Task.isCancelled {
            let service = IOIteratorNext(iterator)
            guard service != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(service) }
            let allowed = [
                "IOHIDDevice", "IOHIDEventService", "AppleDeviceManagementHIDEventService",
                "AppleBluetoothHIDDevice",
            ]
            guard allowed.contains(where: { IOObjectConformsTo(service, $0) != 0 }),
                let percent = level(property(service, "BatteryPercent"))
            else { continue }
            let device = hidParent(of: service)
            defer { if let device { IOObjectRelease(device) } }
            let root = device ?? service
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(root, &id) == KERN_SUCCESS,
                property(service, "Connected") as? Bool != false,
                property(root, "Connected") as? Bool != false,
                property(service, "Built-In") as? Bool != true,
                property(root, "Built-In") as? Bool != true
            else { continue }
            let page = property(root, "PrimaryUsagePage") as? Int
            let usage = property(root, "PrimaryUsage") as? Int
            rows.append(Self(id: id, name: label(page: page, usage: usage), percent: percent))
        }
        return distinct(rows)
    }

    private static func property(_ service: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// An accessory may expose both an IOHIDDevice and a battery event service under it.
    /// Return an owned reference only when a parent HID device was found.
    private static func hidParent(of service: io_registry_entry_t, depth: Int = 0) -> io_registry_entry_t? {
        guard depth < 6, IOObjectConformsTo(service, "IOHIDDevice") == 0 else { return nil }
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        if IOObjectConformsTo(parent, "IOHIDDevice") != 0 { return parent }
        defer { IOObjectRelease(parent) }
        return hidParent(of: parent, depth: depth + 1)
    }

    static func level(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let percent = Int(exactly: number.doubleValue), (0...100).contains(percent)
        else { return nil }
        return percent
    }

    static func label(page: Int?, usage: Int?) -> String {
        switch (page, usage) {
        case (1, 2): return "鼠标"
        case (1, 6), (1, 7): return "键盘"
        case (1, 4), (1, 5): return "游戏控制器"
        case (13, 5): return "触控板"
        default: return "外设"
        }
    }

    static func distinct(_ rows: [Self]) -> [Self] {
        let unique = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { existing, _ in existing })
        let grouped = Dictionary(grouping: unique.values, by: \.name)
        return grouped.keys.sorted()
            .flatMap { name -> [Self] in
                let group = (grouped[name] ?? []).sorted { $0.id < $1.id }
                guard group.count > 1 else { return group }
                return group.enumerated()
                    .map { index, item in
                        Self(id: item.id, name: "\(name) \(index + 1)", percent: item.percent)
                    }
            }
    }
}
