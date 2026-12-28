import Foundation

/// A private, rolling archive of numeric samples. Only the two edges of the
/// window normally change. One 15-minute file is ~65 KB at one sample/second.
final class DayArchive: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "local.qifu.monitor.day-archive", qos: .utility)
    private let files = FileManager.default
    // Both mutable properties are confined to queue.
    private var breakBeforeNext = false
    private var failed = false
    var hasError: Bool { queue.sync { failed } }

    init(directory: URL) { self.directory = directory }

    func read(now: Date) async -> [DayPoint] {
        await withCheckedContinuation { continuation in
            read(now: now) { continuation.resume(returning: $0) }
        }
    }

    // Enqueue synchronously before later appends. The actual IO stays on the worker queue.
    func read(now: Date, completion: @escaping @Sendable ([DayPoint]) -> Void) {
        queue.async { [self] in
            failed = false
            completion(restore(now))
        }
    }

    func append(_ points: [DayPoint], completion: (@Sendable (Bool) -> Void)? = nil) {
        guard !points.isEmpty else { return }
        queue.async { [self] in
            failed = false
            do { try store(points) }
            catch {
                failed = true
                breakBeforeNext = true
            }
            completion?(failed)
        }
    }

    /// A barrier with respect to pending reads and writes, including on opt-out.
    func clear() {
        queue.sync {
            breakBeforeNext = true
            failed = false
            do {
                for slot in try index(create: false) {
                    do { try files.removeItem(at: url(slot)) }
                    catch { failed = true }
                }
            } catch { failed = true }
        }
    }

    func flush() { queue.sync {} }

    private static func slot(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSinceReferenceDate / 900))
    }

    private func url(_ slot: Int) -> URL { directory.appendingPathComponent("\(slot).und1") }

    private func index(create: Bool) throws -> [Int] {
        if !files.fileExists(atPath: directory.path) {
            guard create else { return [] }
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            var root = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        let attributes = try files.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        if attributes[.posixPermissions] as? Int != 0o700 {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        return try files.contentsOfDirectory(atPath: directory.path).compactMap { name in
            guard name.hasSuffix(".und1"), let slot = Int(name.dropLast(5)),
                  name == "\(slot).und1" else { return nil }
            return slot
        }.sorted()
    }

    private func restore(_ now: Date) -> [DayPoint] {
        guard Self.validDate(now) else { return [] }
        let cutoff = now.addingTimeInterval(-86_400)
        let validSlots = Self.slot(cutoff)...Self.slot(now)
        var output: [DayPoint] = []
        var interrupted = true
        do {
            for slot in try index(create: false) {
                do {
                    guard validSlots.contains(slot) else {
                        try files.removeItem(at: url(slot))
                        continue
                    }
                    let page = try load(slot)
                    let start = output.count
                    for var row in page.rows where cutoff <= row.date && row.date <= now {
                        if interrupted || output.last.map({ !row.follows($0) }) == true {
                            row.beginsSampling = true
                        }
                        output.append(row)
                        interrupted = false
                    }
                    interrupted = interrupted || page.brokenTail
                    // Purge expired and future points even in partially retained files.
                    if output.count - start != page.rows.count {
                        try save(Array(output[start...]), slot: slot)
                    }
                } catch {
                    failed = true
                    interrupted = true
                }
            }
        } catch { failed = true }
        return output
    }

    private func store(_ input: [DayPoint]) throws {
        var batch: [DayPoint] = []
        for var row in input {
            guard Self.valid(row) else { breakBeforeNext = true; continue }
            // A clock correction replaces the old suffix, including earlier
            // writes on disk. Sorting the input would join two different runs.
            while let previous = batch.last, row.date <= previous.date {
                batch.removeLast()
                breakBeforeNext = true
            }
            if breakBeforeNext { row.beginsSampling = true }
            batch.append(row)
            breakBeforeNext = false
        }
        guard let end = batch.last?.date else { return }
        let cutoff = end.addingTimeInterval(-86_400)
        let recent = batch.drop(while: { $0.date < cutoff })
        guard let first = recent.first?.date else { return }
        let groups = Dictionary(grouping: recent, by: { Self.slot($0.date) })
        let existing = Set(try index(create: true))
        let startSlot = Self.slot(first)
        let oldest = Self.slot(cutoff)
        let rolledBack = existing.contains { $0 > startSlot }
        for slot in existing.union(groups.keys).sorted() {
            if slot < oldest || (slot >= startSlot && groups[slot] == nil) {
                try files.removeItem(at: url(slot))
                continue
            }
            guard slot == oldest || groups[slot] != nil else { continue }
            let page = existing.contains(slot) ? try load(slot) : Page()
            var kept = page.rows.filter { $0.date >= cutoff && $0.date < first }
            if var added = groups[slot] {
                if slot == startSlot && (rolledBack || page.brokenTail || page.rows.last.map({ $0.date >= first }) == true) {
                    added[0].beginsSampling = true
                }
                kept.append(contentsOf: added)
            } else if kept.count == page.rows.count { continue }
            try save(kept, slot: slot)
        }
    }

    private struct Page {
        var rows: [DayPoint] = []
        var brokenTail = false
    }

    // v1: eight little-endian doubles, flags, then a checksum for accidental
    // damage. Negative one is reserved for a missing (non-negative) measurement.
    private static let stride = 72
    private static func validDate(_ date: Date) -> Bool {
        abs(date.timeIntervalSinceReferenceDate) < 100_000_000_000
    }
    private static func valid(_ p: DayPoint) -> Bool {
        func valid(_ value: Double?, _ limit: Double) -> Bool {
            value.map { (0...limit).contains($0) } ?? true
        }
        return validDate(p.date) && (0...3).contains(p.warning)
            && valid(p.cpu, 100) && valid(p.battery, 100) && valid(p.memoryGB, 1_000_000)
            && valid(p.powerWatts, 100_000) && valid(p.systemWatts, 100_000)
            && valid(p.downMB, 1_000_000_000) && valid(p.upMB, 1_000_000_000)
    }

    private static func checksum(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
        var value: UInt32 = 2_166_136_261
        for index in offset..<(offset + 68) { value = (value ^ UInt32(bytes[index])) &* 16_777_619 }
        return value
    }

    private func save(_ rows: [DayPoint], slot: Int) throws {
        let file = url(slot)
        guard !rows.isEmpty else { try files.removeItem(at: file); return }
        var data = Data(count: rows.count * Self.stride)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (index, row) in rows.enumerated() {
                let base = index * Self.stride
                let numbers = [row.date.timeIntervalSinceReferenceDate, row.cpu, row.memoryGB, row.battery,
                               row.powerWatts, row.systemWatts, row.downMB, row.upMB]
                for (field, number) in numbers.enumerated() {
                    bytes.storeBytes(of: (number ?? -1).bitPattern.littleEndian,
                                     toByteOffset: base + field * 8, as: UInt64.self)
                }
                let flags = UInt32(row.warning * 4 + (row.beginsSampling ? 2 : 0) + (row.onBattery ? 1 : 0))
                bytes.storeBytes(of: flags.littleEndian, toByteOffset: base + 64, as: UInt32.self)
                let checksum = Self.checksum(UnsafeRawBufferPointer(bytes), offset: base)
                bytes.storeBytes(of: checksum.littleEndian, toByteOffset: base + 68, as: UInt32.self)
            }
        }
        try data.write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func load(_ slot: Int) throws -> Page {
        let file = url(slot)
        let attrs = try files.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let length = attrs[.size] as? Int, length <= 1_800 * Self.stride else {
            return Page(brokenTail: true)
        }
        let data = try Data(contentsOf: file)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Page in
            var page = Page()
            page.rows.reserveCapacity(data.count / Self.stride)
            for index in 0..<(data.count / Self.stride) {
                let base = index * Self.stride
                func word(_ offset: Int) -> UInt32 {
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: base + offset, as: UInt32.self))
                }
                func number(_ field: Int) -> Double {
                    let bits = bytes.loadUnaligned(fromByteOffset: base + field * 8, as: UInt64.self)
                    return Double(bitPattern: UInt64(littleEndian: bits))
                }
                func optional(_ field: Int) -> Double? {
                    let value = number(field)
                    return value == -1 ? nil : value
                }
                guard Self.checksum(bytes, offset: base) == word(68) else {
                    page.brokenTail = true
                    continue
                }
                let flags = word(64)
                let row = DayPoint(
                    date: Date(timeIntervalSinceReferenceDate: number(0)), cpu: optional(1),
                    memoryGB: optional(2), battery: optional(3), onBattery: flags & 1 != 0,
                    beginsSampling: flags & 2 != 0 || page.brokenTail, powerWatts: optional(4),
                    systemWatts: optional(5), downMB: optional(6), upMB: optional(7), warning: Int(flags >> 2))
                guard Self.valid(row), Self.slot(row.date) == slot,
                      page.rows.last.map({ $0.date < row.date }) ?? true else {
                    page.brokenTail = true
                    continue
                }
                page.rows.append(row)
                page.brokenTail = false
            }
            if data.count % Self.stride != 0 { page.brokenTail = true }
            return page
        }
    }
}
