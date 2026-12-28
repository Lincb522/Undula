import AppKit
import SwiftUI
import XCTest
@testable import Qifu

final class ToolsTests: XCTestCase {
    private let sample = [
        LocalPort(pid: 287, name: "service", family: .ipv4, host: "127.0.0.1", port: 8000),
        LocalPort(pid: 194, name: "worker", family: .ipv4, host: "*", port: 3000),
        LocalPort(pid: 194, name: "worker", family: .ipv6, host: "::1", port: 3000),
        LocalPort(pid: 909, name: "script", family: .ipv6, host: "fe80::1%en0", port: 3000)
    ]

    func testGroupsPreserveBindingsAndOwners() {
        let groups = PortGroup.groups(sample)
        XCTAssertEqual(groups.map(\.id), [3000, 8000])
        XCTAssertEqual(groups.first?.owners, [194, 909])
        XCTAssertEqual(groups.first?.endpoints.map(\.address),
                       ["127.0.0.1:3000", "[::1]:3000", "[fe80::1%en0]:3000"])
    }

    func testLocalAddressTextNeverMatchesByPortSubstringAlone() {
        for input in ["localhost:3000", "http://localhost:3000/dev?x=2", "https://127.0.0.1:3000/",
                      "http://[::1]:3000/", ":3000"] {
            XCTAssertEqual(LocalPort.filtered(sample, by: input).count, 3, input)
        }
        XCTAssertNil(LocalPort.exactPort("https://example.invalid:3000"))
        XCTAssertNil(LocalPort.exactPort("http://localhost:65536"))
        XCTAssertNil(LocalPort.exactPort("::1"))
    }

    @MainActor func testToolsFitAndDoNotStartWatchingOnOpen() throws {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.windowVisible = false
        XCTAssertEqual(model.toolTab, .ports)
        for tool in ToolTab.allCases {
            model.openTool(tool)
            let view = NSHostingView(rootView: Dashboard(model: model))
            view.frame = CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, CGSize(width: mainWidth, height: mainHeight))
            XCTAssertFalse(model.toolBusy)
            XCTAssertNil(model.runWatch.active)
            XCTAssertFalse(model.awayWatch.isRunning)
        }
    }

    @MainActor func testLocatePinsStartTimeAndRejectsReusedPid() throws {
        let model = Monitor()
        defer { model.fans.shutdown() }
        let process = WatchedProcess(pid: 123, name: "swift", started: 1_790_000_005_020_919)
        model.openTool(.ports)
        model.locate(process)
        XCTAssertEqual(model.feature, .tasks)
        let original = try XCTUnwrap(model.locatedTask)
        XCTAssertEqual(original, RunningID(pid: 123, start: timeval(tv_sec: 1_790_000_005, tv_usec: 20919)))
        let reused = RunningTask(id: RunningID(pid: 123, start: timeval(tv_sec: 1_790_000_006, tv_usec: 20919)),
                                 parent: 1, uid: getuid(), name: "swift", cpu: nil, resident: nil, threads: nil,
                                 app: nil, tool: nil)
        let list = TaskOutline([reused], grouped: false, query: "123", disclosure: TaskDisclosure())
        XCTAssertNil(list.pinned(original))
        model.openRun(process: process)
        XCTAssertEqual(model.feature, .tools)
        XCTAssertEqual(model.toolTab, .run)
        XCTAssertNil(model.locatedTask)
        XCTAssertEqual(model.runTarget, process)
        XCTAssertNil(model.runWatch.active)
    }
}
