import Darwin
import Foundation

/// One system-wide VM snapshot. Swap and purgeable memory are not part of usedBytes.
struct MemoryReading: Sendable {
    let usedBytes: UInt64
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let purgeableBytes: UInt64
    let totalBytes: UInt64
    let swapUsedBytes: UInt64?
    /// Cumulative count across the entire host, including automatic reclamation.
    let purgedPages: UInt64
    /// File-backed pages currently resident in RAM, including pages still in use.
    /// This is neither the purgeable counter nor an estimate of recoverable bytes.
    var fileBackedBytes: UInt64? = nil

    static func read() -> Self? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        return read(host: host, totalBytes: ProcessInfo.processInfo.physicalMemory)
    }

    static func read(host: host_t, totalBytes: UInt64) -> Self? {
        var info = vm_statistics64_data_t()
        let word = MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / word)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        // The SDK may expose newer counters than the running kernel returns.
        guard result == KERN_SUCCESS,
            let lastOffset = MemoryLayout<vm_statistics64_data_t>.offset(of: \.internal_page_count),
            Int(count) * word >= lastOffset + MemoryLayout.size(ofValue: info.internal_page_count)
        else { return nil }
        return snapshot(
            info, pageSize: UInt64(vm_kernel_page_size), totalBytes: totalBytes, swapUsedBytes: readSwap())
    }

    static func snapshot(
        _ info: vm_statistics64_data_t, pageSize: UInt64, totalBytes: UInt64, swapUsedBytes: UInt64?
    ) -> Self? {
        guard pageSize > 0, pageSize.nonzeroBitCount == 1, totalBytes >= pageSize else { return nil }
        let capacity = totalBytes / pageSize
        let anonymous = UInt64(info.internal_page_count)
        let purgeable = UInt64(info.purgeable_count)
        let wired = UInt64(info.wire_count)
        let compressed = UInt64(info.compressor_page_count)
        guard max(anonymous, purgeable, wired, compressed) <= capacity else { return nil }

        // Use the physical compressor footprint. Count neither file-backed cache
        // nor the uncompressed size of data in the compressor.
        let app = anonymous - min(anonymous, purgeable)
        let used = min(capacity, app + wired + compressed)
        return Self(
            usedBytes: used * pageSize, appBytes: app * pageSize, wiredBytes: wired * pageSize,
            compressedBytes: compressed * pageSize, purgeableBytes: purgeable * pageSize,
            totalBytes: totalBytes, swapUsedBytes: swapUsedBytes, purgedPages: info.purges,
            fileBackedBytes: UInt64(info.external_page_count) <= capacity
                ? UInt64(info.external_page_count) * pageSize : nil)
    }

    private static func readSwap() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        var mib: [Int32] = [CTL_VM, VM_SWAPUSAGE]
        guard sysctl(&mib, 2, &usage, &size, nil, 0) == 0, size == MemoryLayout<xsw_usage>.size,
            usage.xsu_used <= usage.xsu_total
        else { return nil }
        return usage.xsu_used
    }
}
