import AppKit
import XCTest

@testable import Qifu

final class ProcessAppearanceTests: XCTestCase {
    private func classify(
        _ name: String, _ pid: pid_t = 905, uid: uid_t = 501, app: Bool = false, developer: Bool = false
    ) -> ProcessCategory {
        ProcessCategory.classify(name: name, pid: pid, uid: uid, application: app, developer: developer)
    }

    func testCategoryUsesExistingMetadataBeforeExactNameHints() {
        XCTAssertEqual(classify("Xcode", app: true, developer: true), .application)
        XCTAssertEqual(classify("swift-frontend", app: true), .application)
        XCTAssertEqual(classify("custom", developer: true), .development)
        XCTAssertEqual(classify("SourceKitService"), .development)
        XCTAssertEqual(classify("XCBuildService"), .development)
        XCTAssertEqual(classify("swift-frontend"), .development)
        XCTAssertEqual(classify("swift-frontend-helper"), .other)
        XCTAssertEqual(classify("ld"), .other)
        XCTAssertEqual(classify("Worker"), .other)
        XCTAssertEqual(classify("kernel_task", 0), .system)
        XCTAssertEqual(classify("launchd", 1), .system)
        XCTAssertEqual(classify("Worker", uid: 0), .system)
    }

    @MainActor func testLegendDoesNotDependOnColourAlone() {
        let categories = ProcessCategory.allCases
        XCTAssertEqual(Set(categories.map(\.title)).count, categories.count)
        XCTAssertEqual(Set(categories.map(\.symbol)).count, categories.count)
        for category in categories {
            XCTAssertFalse(category.explanation.isEmpty)
            XCTAssertNotNil(NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil))
        }
    }

    @MainActor func testIconIsResolvedOnceAndNeverInheritedByAReusedPID() {
        let first = RunningID(pid: 505, start: timeval(tv_sec: 100, tv_usec: 1))
        let second = RunningID(pid: 505, start: timeval(tv_sec: 100, tv_usec: 2))
        let firstIcon = NSImage(size: .init(width: 16, height: 16))
        let secondIcon = NSImage(size: .init(width: 18, height: 18))
        var slot = ProcessIconSlot()
        var calls = 0
        for _ in 0..<100 {
            slot.resolve(first, appPID: 505, terminated: false) {
                calls += 1
                return firstIcon
            }
        }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(slot.image === firstIcon)
        slot.resolve(second, appPID: 505, terminated: false) { secondIcon }
        XCTAssertTrue(slot.image === secondIcon)
        slot.resolve(second, appPID: 505, terminated: true) {
            XCTFail("Ended app")
            return firstIcon
        }
        XCTAssertNil(slot.image)
        slot.resolve(second, appPID: 506, terminated: false) {
            XCTFail("PID mismatch")
            return firstIcon
        }
        XCTAssertNil(slot.image)
    }

    func testMissingArtworkIsCached() {
        var slot = ProcessIconSlot()
        let id = RunningID(pid: 18, start: timeval(tv_sec: 100, tv_usec: 0))
        var calls = 0
        for _ in 0..<20 {
            slot.resolve(id, appPID: 18, terminated: false) {
                calls += 1
                return nil
            }
        }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(slot.image)
    }
}
