import AppKit
import SwiftUI
import XCTest

@testable import Qifu

@MainActor private final class MemoryFixtures: MemoryApplicationSource {
    var items: [MemoryApplication] = []
    var exits: Set<RunningID> = []
    var refuses: Set<RunningID> = []
    var pending: Set<RunningID> = []
    var requested: [RunningID] = []
    var fail = false
    var duringList: (() async -> Void)?

    func list() async throws -> [MemoryApplication] {
        await duringList?()
        if fail { throw CocoaError(.fileReadNoPermission) }
        return items.filter { !exits.contains($0.id) }
    }

    func requestQuit(_ app: MemoryApplication) -> Bool {
        requested.append(app.id)
        if refuses.contains(app.id) { return false }
        if !pending.contains(app.id) { exits.insert(app.id) }
        return true
    }

    func hasExited(_ app: MemoryApplication) -> Bool { exits.contains(app.id) }

    func app(_ pid: pid_t, start: Int = 1) -> MemoryApplication {
        let id = RunningID(pid: pid, start: timeval(tv_sec: start, tv_usec: 0))
        let task = RunningTask(
            id: id, parent: 1, uid: getuid(), name: "Mock",
            cpu: nil, resident: 512, threads: nil, app: nil, tool: nil)
        return MemoryApplication(task: task, name: "Mock", bytes: 512)
    }
}

final class MemoryCleanerTests: XCTestCase {
    @MainActor func testExitCancelsQueuedCleanupAndRejectsNewRequests() async throws {
        let source = MemoryFixtures()
        let cleaner = MemoryCleaner(
            source: source, reading: { nil },
            refreshSystem: { XCTFail("No authorization after exit"); return .cancelled })
        cleaner.start(.systemCache)
        let pending = try XCTUnwrap(cleaner.cancelForExit())
        XCTAssertTrue(pending.isCancelled)
        await pending.value
        cleaner.start(.systemCache)
        XCTAssertNil(cleaner.cancelForExit())
        XCTAssertNil(cleaner.report)
        XCTAssertFalse(cleaner.busy)
        XCTAssertTrue(source.requested.isEmpty)
    }

    @MainActor func testExitInterruptsAuthorizationAndSkipsFurtherCleanup() async throws {
        let started = expectation(description: "Waiting for the simulated runner")
        let source = MemoryFixtures()
        var stops = 0
        let cleaner = MemoryCleaner(
            source: source, reading: { nil },
            releaseLocal: { XCTFail("No fallback during exit"); return CacheResponse(status: KERN_FAILURE) },
            refreshSystem: {
                started.fulfill()
                let reply = await SystemCacheEngine.waitForReply(
                    timeout: .seconds(5), running: { true }, stop: { stops += 1 }
                ) { XCTFail("Cancelled runner cannot provide a result"); return .completed }
                XCTAssertEqual(reply, .failed(nil))
                // Even a late success must not let the second phase begin.
                return .completed
            }, settle: .zero)
        cleaner.start(.combined)
        cleaner.start(.local)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(cleaner.busy)
        let pending = try XCTUnwrap(cleaner.cancelForExit())
        XCTAssertNotNil(cleaner.cancelForExit())
        await pending.value
        XCTAssertEqual(stops, 1)
        XCTAssertNil(cleaner.cancelForExit())
        XCTAssertNil(cleaner.report)
        XCTAssertFalse(cleaner.busy)
        XCTAssertTrue(source.requested.isEmpty)
    }

    @MainActor func testExitStopsWaitingWithoutRepeatingApplicationQuit() async throws {
        let started = expectation(description: "Simulated quit in progress")
        let source = MemoryFixtures()
        let app = source.app(51)
        source.items = [app]
        source.pending.insert(app.id)
        let cleaner = MemoryCleaner(source: source, reading: { started.fulfill(); return nil })
        await cleaner.refresh()
        cleaner.toggle(app.id)
        cleaner.start(.quit(cleaner.picked))
        await fulfillment(of: [started], timeout: 2)
        let pending = try XCTUnwrap(cleaner.cancelForExit())
        await pending.value
        XCTAssertEqual(source.requested, [app.id])
        XCTAssertTrue(source.exits.isEmpty)
        XCTAssertNil(cleaner.report)
        XCTAssertFalse(cleaner.busy)
    }

    @MainActor func testLocalRequestIsManualAndCannotQuitAppsOrDoubleRun() async throws {
        let source = MemoryFixtures()
        source.items = [source.app(50)]
        var snapshots: [UInt64] = [16384, 32768]
        var calls = 0
        let cleaner = MemoryCleaner(
            source: source, footprint: { snapshots.removeFirst() },
            releaseLocal: {
                calls += 1
                try? await Task.sleep(for: .milliseconds(60))
                return CacheResponse(status: KERN_SUCCESS, localBytes: 65536)
            }, settle: .zero)
        await cleaner.refresh()
        XCTAssertTrue(cleaner.picked.isEmpty)
        cleaner.toggle(source.items[0].id)
        XCTAssertEqual(calls, 0)
        async let first: Void = cleaner.perform(.local)
        async let second: Void = cleaner.perform(.local)
        _ = await (first, second)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(source.requested.isEmpty)
        let report = try XCTUnwrap(cleaner.report)
        XCTAssertEqual(report.localBefore, 16384)
        XCTAssertEqual(report.localAfter, 32768)
        XCTAssertEqual(report.releasedBytes, 65536)
        XCTAssertEqual(report.summary, "Undula 释放 64 KB")
        XCTAssertFalse(cleaner.busy)
    }

    @MainActor func testAccessDeniedDoesNotPublishFootprintsOrClaimSavings() async throws {
        var reads = 0
        let source = MemoryFixtures()
        let cleaner = MemoryCleaner(
            source: source, footprint: {
                reads += 1
                return reads == 1 ? 32768 : 8192
            },
            releaseLocal: { CacheResponse(status: 8, localBytes: 8192) }, settle: .zero)
        await cleaner.perform(.local)
        let report = try XCTUnwrap(cleaner.report)
        XCTAssertNil(report.localBefore)
        XCTAssertNil(report.localAfter)
        XCTAssertEqual(reads, 1)
        XCTAssertNil(report.releasedBytes)
        XCTAssertEqual(report.summary, "未回收缓存")
        XCTAssertEqual(report.errorDetail, "KERN_NO_ACCESS (8)")
        XCTAssertFalse(cleaner.busy)
        XCTAssertTrue(source.requested.isEmpty)
    }

    @MainActor func testZeroAndMissingReadingsDoNotUseFootprintDeltaAsRelease() async throws {
        for value: UInt64? in [0, nil] {
            var readings: [UInt64] = [65536, 32768]
            let cleaner = MemoryCleaner(
                source: MemoryFixtures(), footprint: { readings.removeFirst() },
                releaseLocal: { CacheResponse(status: KERN_SUCCESS, localBytes: value) }, settle: .zero)
            await cleaner.perform(.local)
            let report = try XCTUnwrap(cleaner.report)
            XCTAssertEqual(report.releasedBytes, value)
            XCTAssertEqual(report.summary, value == nil ? "无法确认释放量" : "本次释放 0 B")
            XCTAssertNil(report.errorDetail)
        }
    }

    @MainActor func testPopoverAndConfirmationIgnoreSingleLineParent() {
        func size(_ content: some View) -> CGSize {
            let view = NSHostingView(rootView: content)
            view.layoutSubtreeIfNeeded()
            return view.fittingSize
        }

        let denied = MemoryReport(cache: CacheResponse(status: KERN_NO_ACCESS), applications: [])
        let popover = MemoryResultView(report: denied)
        let sizeAtRest = size(popover)
        XCTAssertEqual(sizeAtRest.width, 394)
        XCTAssertEqual(size(popover.lineLimit(1).minimumScaleFactor(0.88)), sizeAtRest)
        // Header, padding, footer and gaps take 158 pt. The guidance needs at least two lines.
        XCTAssertGreaterThan(sizeAtRest.height, 188)

        let cleaner = MemoryCleaner(source: MemoryFixtures(), releaseLocal: {
            XCTFail("Presentation must not initiate a cleanup")
            return CacheResponse(status: KERN_FAILURE)
        })
        let sheet = MemoryConfirmation(plan: .local, cleaner: cleaner) { _ in XCTFail("Unexpected confirmation") }
        XCTAssertEqual(size(sheet.lineLimit(1)), size(sheet))
        XCTAssertNil(cleaner.report)
    }

    @MainActor func testLongQuitSelectionScrollsWithoutPushingAwayConfirmation() async {
        let source = MemoryFixtures()
        source.items = (10...59).map { source.app(pid_t($0)) }
        let cleaner = MemoryCleaner(source: source, releaseLocal: {
            XCTFail("Selection must not initiate cleanup")
            return CacheResponse(status: KERN_FAILURE)
        })
        await cleaner.refresh()
        func fittingHeight() -> CGFloat {
            let sheet = MemoryConfirmation(plan: .quit(cleaner.picked), cleaner: cleaner) { _ in
                XCTFail("Presentation must not submit a quit request")
            }
            let view = NSHostingView(rootView: sheet.lineLimit(1))
            view.layoutSubtreeIfNeeded()
            return view.fittingSize.height
        }
        cleaner.toggle(source.items[0].id)
        let one = fittingHeight()
        for item in source.items[1..<6] { cleaner.toggle(item.id) }
        let six = fittingHeight()
        for item in source.items.dropFirst(6) { cleaner.toggle(item.id) }
        XCTAssertGreaterThan(six, one)
        XCTAssertEqual(fittingHeight(), six)
        XCTAssertTrue(source.requested.isEmpty)
    }

    @MainActor func testRefreshDropsStaleSelectionAndReadFailureClearsTargets() async {
        let source = MemoryFixtures()
        let item = source.app(49)
        source.items = [item]
        let cleaner = MemoryCleaner(
            source: source,
            releaseLocal: {
                XCTFail("Unexpected release")
                return CacheResponse(status: KERN_FAILURE)
            },
            settle: .zero)
        await cleaner.refresh()
        cleaner.toggle(item.id)
        source.items = [source.app(49, start: 2)]
        await cleaner.refresh()
        XCTAssertTrue(cleaner.picked.isEmpty)
        await cleaner.perform(.quit([item]))
        XCTAssertTrue(source.requested.isEmpty)
        cleaner.toggle(source.items[0].id)
        source.fail = true
        await cleaner.refresh()
        XCTAssertTrue(cleaner.listFailed)
        XCTAssertTrue(cleaner.selected.isEmpty)
        XCTAssertTrue(cleaner.rows.isEmpty)
    }

    @MainActor func testOnlySelectedAppsReceiveOneGracefulRequestAndResultsDistinguishTimeout() async {
        let source = MemoryFixtures()
        let items = (51...55).map { source.app(pid_t($0)) }
        source.items = items
        let cleaner = MemoryCleaner(
            source: source,
            releaseLocal: {
                XCTFail("App quit must not trigger cache reclamation")
                return CacheResponse(status: KERN_FAILURE)
            }, settle: .zero, exitTimeout: .zero)
        await cleaner.refresh()
        for item in items.prefix(4) { cleaner.toggle(item.id) }
        source.pending = [items[1].id]
        source.refuses = [items[2].id]
        source.exits = [items[3].id]
        await cleaner.perform(.quit(cleaner.picked))
        XCTAssertEqual(source.requested, items.prefix(3).map(\.id))
        XCTAssertEqual(cleaner.report?.applications.map(\.state), [.exited, .waiting, .refused, .skipped])
        XCTAssertEqual(cleaner.report?.summary, "已退出 1 / 4 个应用")
        XCTAssertTrue(cleaner.selected.isEmpty)
    }

    @MainActor func testBothCleanupModesFitAndShortcutPreservesDiskState() {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.cleanupMode = .disk
        model.cleanup.days = 90
        model.select(.cleanup)
        for mode in [CleanupMode.disk, .memory] {
            if mode == .memory { model.openMemoryCleanup() }
            XCTAssertEqual(model.feature, .cleanup)
            XCTAssertEqual(model.cleanupMode, mode)
            XCTAssertEqual(model.cleanup.days, 90)
            let view = NSHostingView(rootView: Dashboard(model: model))
            view.frame = CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, CGSize(width: mainWidth, height: mainHeight))
        }
    }
}

extension MemoryCleanerTests {
    func testCleanupConfirmationButtonTitles() {
        XCTAssertEqual(CleanupRequest.combined.action, "授权并清理")
        XCTAssertEqual(CleanupRequest.systemCache.action, "授权并清理")
        XCTAssertEqual(CleanupRequest.local.action, "仅清理 Undula")
        XCTAssertEqual(CleanupRequest.quit([]).action, "请求退出")
    }

    @MainActor func testCombinedScopeAndConfirmationAreExplicit() {
        XCTAssertEqual(CleanupRequest.selected(system: true, local: true)?.id, "combined")
        XCTAssertEqual(CleanupRequest.selected(system: true, local: false)?.id, "systemCache")
        XCTAssertEqual(CleanupRequest.selected(system: false, local: true)?.id, "local")
        XCTAssertNil(CleanupRequest.selected(system: false, local: false))
        let cleaner = MemoryCleaner(source: MemoryFixtures(), refreshSystem: {
            XCTFail("Must not authorize on presentation")
            return .cancelled
        })
        let sheet = MemoryConfirmation(plan: .combined, cleaner: cleaner) { _ in XCTFail("Unexpected confirmation") }
        let view = NSHostingView(rootView: sheet.lineLimit(1))
        view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(view.fittingSize.height, 550)
        XCTAssertNil(cleaner.report)
    }

    @MainActor func testCombinedCanRunWhileLoadingAndDoesNotCreditHostChanges() async throws {
        let source = MemoryFixtures()
        source.items = [source.app(31)]
        var steps = [String]()
        let cleaner = MemoryCleaner(
            source: source, reading: {
                let first = steps.isEmpty
                steps.append(first ? "before" : "after")
                return MemoryReading(
                    usedBytes: first ? 150_000 : 100_000, appBytes: 50_000, wiredBytes: 0,
                    compressedBytes: 0, purgeableBytes: 0, totalBytes: 300_000,
                    swapUsedBytes: first ? 600 : 400, purgedPages: 0, fileBackedBytes: first ? 90_000 : 10_000)
            }, releaseLocal: {
                steps.append("local")
                return CacheResponse(status: KERN_SUCCESS, localBytes: 1_024)
            }, refreshSystem: {
                steps.append("system")
                return .completed
            }, settle: .zero)
        source.duringList = { [weak cleaner] in await cleaner?.perform(.combined) }
        await cleaner.refresh()
        XCTAssertEqual(steps, ["before", "system", "local", "after"])
        let report = try XCTUnwrap(cleaner.report)
        XCTAssertEqual(report.system, .completed)
        XCTAssertEqual(report.before?.fileBackedBytes, 90_000)
        XCTAssertEqual(report.after?.fileBackedBytes, 10_000)
        XCTAssertEqual(report.after?.swapUsedBytes, 400)
        XCTAssertEqual(report.releasedBytes, 1_024)
        XCTAssertTrue(source.requested.isEmpty)
        XCTAssertFalse(cleaner.busy)
    }

    @MainActor func testCombinedStopsOnCancelledOrUnconfirmedAuthorization() async throws {
        for result: SystemCacheResult in [.cancelled, .denied(8), .unavailable, .timedOut, .failed(1)] {
            var reads = 0
            let source = MemoryFixtures()
            let cleaner = MemoryCleaner(
                source: source, reading: { reads += 1; return nil },
                releaseLocal: { XCTFail("Unexpected fallback"); return CacheResponse(status: KERN_FAILURE) },
                refreshSystem: { result }, settle: .zero)
            await cleaner.perform(.combined)
            let report = try XCTUnwrap(cleaner.report)
            XCTAssertEqual(report.system, result)
            XCTAssertEqual(reads, 1)
            XCTAssertNil(report.cache)
            XCTAssertNil(report.releasedBytes)
            XCTAssertNil(report.after)
            XCTAssertFalse(cleaner.busy)
            XCTAssertTrue(source.requested.isEmpty)
        }
    }
}
