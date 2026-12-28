import Darwin
import XCTest

@testable import Qifu

final class MemoryReadingTests: XCTestCase {
    func testPhysicalFootprintExcludesPurgeablePagesFileCacheAndSwap() throws {
        var stats = vm_statistics64_data_t()
        stats.internal_page_count = 12
        stats.purgeable_count = 3
        stats.wire_count = 4
        stats.compressor_page_count = 5
        stats.total_uncompressed_pages_in_compressor = 62
        stats.external_page_count = 9
        stats.purges = UInt64(UInt32.max) + 10
        for page: UInt64 in [4_096, 16_384] {
            let reading = try XCTUnwrap(
                MemoryReading.snapshot(stats, pageSize: page, totalBytes: 32 * page, swapUsedBytes: 7 * page))
            XCTAssertEqual(reading.appBytes, 9 * page)
            XCTAssertEqual(reading.wiredBytes, 4 * page)
            XCTAssertEqual(reading.compressedBytes, 5 * page)
            XCTAssertEqual(reading.purgeableBytes, 3 * page)
            XCTAssertEqual(reading.fileBackedBytes, 9 * page)
            XCTAssertEqual(reading.usedBytes, 18 * page)
            XCTAssertEqual(reading.totalBytes, 32 * page)
            XCTAssertEqual(reading.swapUsedBytes, 7 * page)
            XCTAssertEqual(reading.purgedPages, stats.purges)
        }
    }

    func testCounterSkewClampsApplicationAndTotalUsage() throws {
        var stats = vm_statistics64_data_t()
        stats.internal_page_count = 2
        stats.purgeable_count = 3
        stats.wire_count = 2
        stats.compressor_page_count = 3
        let reading = try XCTUnwrap(
            MemoryReading.snapshot(stats, pageSize: 4_096, totalBytes: 16_384, swapUsedBytes: nil))
        XCTAssertEqual(reading.appBytes, 0)
        XCTAssertEqual(reading.usedBytes, reading.totalBytes)
        XCTAssertNil(reading.swapUsedBytes)
    }

    func testMissingPageSizeOrImpossibleCounterRejectsSnapshot() {
        var stats = vm_statistics64_data_t()
        XCTAssertNil(MemoryReading.snapshot(stats, pageSize: 0, totalBytes: 16_384, swapUsedBytes: 0))
        XCTAssertNil(MemoryReading.snapshot(stats, pageSize: 4_096, totalBytes: 0, swapUsedBytes: nil))
        stats.wire_count = .max
        XCTAssertNil(MemoryReading.snapshot(stats, pageSize: 16_384, totalBytes: 1 << 34, swapUsedBytes: nil))
    }
}
