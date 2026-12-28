import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import Qifu

final class MoleTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("MoleTest-" + UUID().uuidString, isDirectory: true)
    private var policy: MolePolicy {
        MolePolicy(home: root, cache: root.appendingPathComponent("DarwinCache"), processes: { [] })
    }
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { [root] in try FileManager.default.removeItem(at: root) }
    }
    @discardableResult private func create(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 64).write(to: url)
        return url
    }
    private func ledger(_ url: URL, _ size: String = "4", covered: String = "", known: String = "true") -> Data {
        var s = stat()
        XCTAssertEqual(lstat(url.path, &s), 0)
        return Data((["inode:\(s.st_dev):\(s.st_ino)", size, "1", known, "User essentials", url.path, covered, ""]
            .joined(separator: "\0")).utf8)
    }

    func testMoleLedgerUsesNulsAndDoesNotDoubleCount() throws {
        let file = try create("Library/Caches/pip/空 格 # literal.bin")
        let dir = file.deletingLastPathComponent()
        let record = ledger(dir, "16")
        let report = try policy.inspect(record + record + ledger(file, covered: dir.path) + ledger(file))
        XCTAssertEqual(report.items.map(\.size), [16384])
        XCTAssertNil(report.items.first?.reason)
        XCTAssertEqual(report.items.first?.path, "~/Library/Caches/pip")
        XCTAssertThrowsError(try policy.inspect(Data(record.dropLast())))
        XCTAssertThrowsError(try policy.inspect(ledger(file, "9223372036854775807")))
        XCTAssertThrowsError(try policy.inspect(ledger(file, "-42")))
        let missing = try policy.inspect(ledger(file, "0", known: "false"))
        XCTAssertTrue(missing.items.isEmpty)
        XCTAssertFalse(missing.issues.isEmpty)
    }
    func testOnlySelectedCachesMoveAndProtectedDataStaysPut() throws {
        let safe = try create("Library/Application Support/Figma/DesktopProfile/v45/Code Cache/js/cache")
            .deletingLastPathComponent()
        let simulator = try create("Library/Developer/CoreSimulator/Devices/ID/data/Library/Caches/persist")
        let archive = try create("Library/Developer/Xcode/Archives/App.xcarchive/Data")
        let secret = try create("Library/Application Support/Figma/Local Storage/leveldb/private")
        let log = try create("Library/Logs/App.log")
        let data = [safe, simulator, archive, secret, log].reduce(Data()) { $0 + ledger($1) }
        let result = try policy.inspect(data)
        XCTAssertEqual(Set(result.items.filter { $0.reason == nil }.map(\.id)), [safe.path, log.path])
        let target = root.appendingPathComponent("TestBin")
        let picked = result.items.filter { $0.id != log.path }
        let outcome = policy.move(picked, verified: result.items, move: { path in
            try FileManager.default.moveItem(at: path, to: target)
        })
        XCTAssertEqual(outcome.moved, [safe.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("cache").path))
        for path in [log, simulator, archive, secret] { XCTAssertTrue(FileManager.default.fileExists(atPath: path.path)) }
    }
    func testNestedEditsAndMissingRecheckBlockMove() throws {
        let file = try create("DarwinCache/clang/ModuleCache/ABC/One.pcm")
        let dir = file.deletingLastPathComponent().deletingLastPathComponent()
        let preview = try policy.inspect(ledger(dir))
        XCTAssertEqual(preview.items.count, 1)
        XCTAssertNil(preview.items.first?.reason)
        XCTAssertTrue(policy.move(preview.items, verified: [], move: { _ in XCTFail() }).moved.isEmpty)
        let other = MolePolicy(home: root, cache: root.appendingPathComponent("DarwinCache"), processes: { ["clang"] })
        XCTAssertTrue(other.move(preview.items, verified: preview.items, move: { _ in XCTFail() }).moved.isEmpty)
        try Data("changed".utf8).write(to: file)
        XCTAssertTrue(policy.move(preview.items, verified: preview.items, move: { _ in XCTFail() }).moved.isEmpty)
        let link = dir.appendingPathComponent("other")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertNotNil(try policy.inspect(ledger(dir)).items.first?.reason)
    }
    func testRejectedPathsAndFileReplacement() throws {
        let file = try create("Library/Logs/A.log")
        let encoded = ledger(file)
        let original = try policy.inspect(encoded)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("original"))
        try create("Library/Logs/A.log")
        XCTAssertTrue(try policy.inspect(encoded).items.isEmpty)
        XCTAssertTrue(policy.move(original.items, verified: original.items, move: { _ in XCTFail() }).moved.isEmpty)
        let parent = root.appendingPathComponent("Library/Caches")
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: file.deletingLastPathComponent())
        let throughLink = parent.appendingPathComponent("A.log")
        XCTAssertTrue(try policy.inspect(ledger(throughLink)).items.isEmpty)
        let external = URL(fileURLWithPath: "/bin/bash")
        XCTAssertTrue(try policy.inspect(ledger(external)).items.isEmpty)
    }
    @MainActor func testStoreEmptySelectionThenRevalidatesOnConfirmation() async throws {
        let file = try create("Library/Logs/test.log")
        let marker = root.appendingPathComponent("simulated-trash")
        let data = ledger(file)
        let store = MoleStore(policy: policy, preview: { _ in .init(ledger: data) },
            move: { try FileManager.default.moveItem(at: $0, to: marker) })
        store.scan()
        await store.operation?.value
        XCTAssertEqual(store.phase, .ready)
        XCTAssertEqual(store.eligibleBytes, 4096)
        XCTAssertTrue(store.picked.isEmpty)
        store.trash(store.items)
        XCTAssertNil(store.operation)
        store.selected.insert(file.path)
        let batch = store.picked
        store.trash(batch)
        await store.operation?.value
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(store.picked.isEmpty)
    }
    @MainActor func testCleanupFollowsLiveWindowDimensionsInAllModes() async throws {
        let file = try create("Library/Logs/" + String(repeating: "Demo", count: 30) + ".log")
        let data = ledger(file)
        let store = MoleStore(policy: policy, preview: { _ in .init(ledger: data) }, move: { _ in XCTFail() })
        store.scan()
        await store.operation?.value
        store.selected.insert(file.path)
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.select(.cleanup)
        let full = CGSize(width: 1300, height: 850)
        model.resizeDashboard = { $0 ? full : WorkspaceWindow.normal }
        model.toggleWorkspaceWide()
        for size in [WorkspaceWindow.normal, CGSize(width: 916, height: 850), CGSize(width: 1173, height: 663),
                     CGSize(width: 1300, height: 606), full] {
            let pageSize = CGSize(width: size.width - 48, height: size.height - 138)
            let remaining = CGSize(width: pageSize.width, height: pageSize.height - 124)
            for mode in CleanupMode.allCases {
                model.cleanupMode = mode
                let host = NSHostingView(rootView: CleanupPage(model: model, size: pageSize))
                host.frame = .init(origin: .zero, size: pageSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize, pageSize)
                let window = NSHostingView(rootView: Dashboard(model: model, liveSize: size))
                window.frame = .init(origin: .zero, size: size)
                window.layoutSubtreeIfNeeded()
                XCTAssertEqual(window.fittingSize, size)
            }
            let list = NSHostingView(rootView: MoleWorkspace(store: store, diskBusy: false, size: remaining))
            list.frame = .init(origin: .zero, size: remaining)
            list.layoutSubtreeIfNeeded()
            XCTAssertEqual(list.fittingSize, remaining)
            XCTAssertEqual(store.picked.map(\.id), [file.path])
        }
    }

    @MainActor func testMolePageFitsAndShipsPreviewResources() throws {
        let model = Monitor()
        defer { model.fans.shutdown() }
        model.select(.cleanup)
        model.cleanupMode = .mole
        let host = NSHostingView(rootView: Dashboard(model: model))
        host.frame = CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, CGSize(width: mainWidth, height: mainHeight))
        for file in ["bin/clean.sh", "lib/clean/dev.sh", "lib/core/common.sh", "preview.sb", "preview.sh", "LICENSE"] {
            let url = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("Mole/" + file)
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: url.path), file)
        }
    }
}
