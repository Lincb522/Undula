import Foundation
import XCTest

@testable import Qifu

final class DeveloperDirectoryTests: XCTestCase {
    @MainActor
    func testRememberCustomDirectoryUntilExplicitReset() throws {
        let suite = "QifuTests.Directory." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let unavailable = FileManager.default.temporaryDirectory
            .appendingPathComponent("构建目录 " + UUID().uuidString, isDirectory: true)
        let first = TaskCenter(defaults: preferences)
        XCTAssertFalse(first.usesCustomDirectory)
        first.setDirectory(unavailable)
        let next = TaskCenter(defaults: preferences)
        XCTAssertTrue(next.usesCustomDirectory)
        XCTAssertEqual(next.root.path, unavailable.standardizedFileURL.path)
        next.setDirectory(BuildHistory.defaultDirectory)
        let reset = TaskCenter(defaults: preferences)
        XCTAssertFalse(reset.usesCustomDirectory)
        XCTAssertEqual(reset.root.path, BuildHistory.defaultDirectory.standardizedFileURL.path)
    }

    func testMissingDirectoryAndEmptyDirectoryHaveDifferentNotices() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let history = BuildHistory()
        let missing = await history.read(from: directory)
        XCTAssertTrue(missing.notice?.contains("目录不存在") == true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let empty = await history.read(from: directory)
        XCTAssertTrue(empty.notice?.contains("未找到构建或测试记录") == true)
    }

    func testActiveBuildAndCompilerDirectoryArguments() {
        let cwd = URL(fileURLWithPath: "/tmp/Xcode 目录", isDirectory: true)
        let task = DeveloperTool.parse("xcodebuild", arguments: ["-derivedDataPath", "Debug Data", "-scheme", "Example"], cwd: cwd)
        XCTAssertEqual(task.buildDirectory?.path, cwd.appendingPathComponent("Debug Data").standardizedFileURL.path)
        XCTAssertFalse(task.matches("Debug Data"))
        XCTAssertEqual(DeveloperTool.parse("xcodebuild", arguments: ["-derivedDataPath", "/Volumes/Build1"]).buildDirectory?.path, "/Volumes/Build1")
        XCTAssertNil(DeveloperTool.parse("xcodebuild", arguments: ["-derivedDataPath", "-scheme"]).buildDirectory)
        XCTAssertNil(DeveloperTool.parse("xcodebuild", arguments: ["-derivedDataPath", "relative"]).buildDirectory)
        XCTAssertNil(DeveloperTool.parse("swiftc", arguments: ["-derivedDataPath", "/private/abc"]).buildDirectory)
        XCTAssertEqual(DeveloperTool.parse("swift-frontend", arguments: ["-index-store-path", "/Volumes/My Build/Index.noindex/DataStore"]).buildDirectory?.path, "/Volumes/My Build")
        XCTAssertEqual(DeveloperTool.parse("clang", arguments: ["-module-cache-path", "/Volumes/My Build/ModuleCache.noindex"]).buildDirectory?.path, "/Volumes/My Build")
    }

    func testCompilerPrefersProjectIndexOverSharedModuleCache() {
        let cache = ["-module-cache-path", "/Build/DerivedData/ModuleCache.noindex"]
        let index = ["-index-store-path", "/Build/DerivedData/Project/Index.noindex/DataStore"]
        for args in [cache + index, index + cache] {
            let tool = DeveloperTool.parse("swift-frontend", arguments: args)
            XCTAssertEqual(tool.buildDirectory?.path, "/Build/DerivedData/Project")
        }
        let fallback = DeveloperTool.parse("swiftc", arguments: cache + ["-index-store-path", "/other"])
        XCTAssertEqual(fallback.buildDirectory?.path, "/Build/DerivedData")
    }

    func testSpotlightPathsStayInsideBuildLogs() {
        let home = URL(fileURLWithPath: "/Users/Example", isDirectory: true)
        func discover(_ rel: String) -> String? {
            BuildDiscovery.indexedDirectory(for: home.appendingPathComponent(rel), under: home)?.path
        }
        XCTAssertEqual(discover("Projects/Foo/Logs/Test/LogStoreManifest.plist"), "/Users/Example/Projects/Foo")
        XCTAssertEqual(discover("DD/Logs/Build/LogStoreManifest.plist"), "/Users/Example/DD")
        for path in ["DD/Logs/Run/LogStoreManifest.plist", "DD/Scripts/Build/LogStoreManifest.plist",
                     "../Other/Logs/Build/LogStoreManifest.plist", ".Trash/DD/Logs/Test/LogStoreManifest.plist",
                     "Library/CloudStorage/DD/Logs/Build/LogStoreManifest.plist"] {
            XCTAssertNil(discover(path))
        }
        XCTAssertNil(BuildDiscovery.path("https://example.invalid"))
        XCTAssertNil(BuildDiscovery.path("/"))
        XCTAssertNil(BuildDiscovery.path("$(HOME)/foo"))
        XCTAssertEqual(BuildDiscovery.path("~/Developer/QA")?.path, FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer/QA").path)
    }

    func testMultipleAutomaticSourcesIncludeRecordsOnceAndHonorPriority() async throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        let standard = temp.appendingPathComponent("DerivedData")
        let project = standard.appendingPathComponent("Project")
        let extra = temp.appendingPathComponent("Release Output")
        for (folder, time) in [(project, 10.0), (extra, 20.0)] {
            let dir = folder.appendingPathComponent("Logs/Build")
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            let entry: [String: Any] = ["fileName": "run.xcactivitylog", "timeStartedRecording": time]
            let data = try PropertyListSerialization.data(fromPropertyList: ["logs": ["one": entry]], format: .binary, options: 0)
            try data.write(to: dir.appendingPathComponent("LogStoreManifest.plist"))
        }
        let result = await BuildHistory().aggregate([
            .init(url: extra, origin: .active), .init(url: standard, origin: .standard),
            .init(url: project, origin: .spotlight), .init(url: extra, origin: .spotlight)])
        XCTAssertNil(result.notice)
        XCTAssertEqual(result.records.map { $0.date.timeIntervalSinceReferenceDate }, [20, 10])
        XCTAssertEqual(result.sources.map(\.origin), [.active, .standard])
    }

    func testActiveCacheDoesNotHideProjectsInConfiguredRoot() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dir = root.appendingPathComponent("Project/Logs/Build")
        try manager.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let entry: [String: Any] = ["fileName": "run.xcactivitylog", "timeStartedRecording": 10.0]
        let data = try PropertyListSerialization.data(fromPropertyList: ["logs": ["one": entry]], format: .binary, options: 0)
        try data.write(to: dir.appendingPathComponent("LogStoreManifest.plist"))
        let history = BuildHistory()
        let active = BuildFolder(url: root, origin: .active)
        let direct = await history.aggregate([active])
        XCTAssertTrue(direct.records.isEmpty, "Process arguments alone must not trigger a directory scan")
        for origin in [BuildFolder.Origin.standard, .xcode, .environment] {
            let configured = BuildFolder(url: root, origin: origin)
            for candidates in [[active, configured], [configured, active]] {
                let result = await history.aggregate(candidates)
                XCTAssertEqual(result.sources.map(\.origin), [origin])
                XCTAssertEqual(result.records.count, 1)
            }
        }
    }

    @MainActor func testManualSelectionDoesNotPullInIndexedLocations() async throws {
        let name = "QifuTests.ManualHistory." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let center = TaskCenter(defaults: defaults)
        center.setDirectory(BuildHistory.defaultDirectory, manual: true)
        XCTAssertTrue(TaskCenter(defaults: defaults).usesCustomDirectory)
        let unavailable = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        center.setDirectory(unavailable, manual: true)
        let report = await center.buildReport()
        XCTAssertTrue(report.records.isEmpty)
        XCTAssertTrue(report.notice?.contains("目录不存在") == true)
        XCTAssertEqual(center.root.path, unavailable.standardizedFileURL.path)
        center.useAutomaticDirectory()
        XCTAssertFalse(TaskCenter(defaults: defaults).usesCustomDirectory)
    }
}

extension DeveloperDirectoryTests {
    func testWorkspaceFromDerivedDataIsOptionalAndStaysWithItsOwnRecords() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let location = root.appendingPathComponent("Example")
        let logs = location.appendingPathComponent("Logs/Build")
        try manager.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let entry: [String: Any] = ["fileName": "first.xcactivitylog", "timeStartedRecording": 50.0]
        try PropertyListSerialization.data(fromPropertyList: ["logs": ["log": entry]], format: .binary, options: 0)
            .write(to: logs.appendingPathComponent("LogStoreManifest.plist"))
        let file = location.appendingPathComponent("info.plist")
        func write(_ path: String) throws {
            try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": path], format: .xml, options: 0)
                .write(to: file)
        }
        let history = BuildHistory()
        try write("/Example App/App.xcodeproj/project.xcworkspace")
        let report = await history.read(from: root)
        XCTAssertEqual(report.records.first?.workspace?.path, "/Example App/App.xcodeproj")
        try write("/Example App/Example.xcworkspace")
        XCTAssertEqual(BuildDiscovery.workspace(in: location)?.path, "/Example App/Example.xcworkspace")
        for invalid in ["Example.xcodeproj", "/App.app", "/one/../two.xcodeproj", "https://demo/Example.xcworkspace"] {
            try write(invalid)
            XCTAssertNil(BuildDiscovery.workspace(in: location))
        }
        try write("/Example App/App.xcodeproj")
        let linked = root.appendingPathComponent("linked.plist")
        try manager.moveItem(at: file, to: linked)
        try manager.createSymbolicLink(at: file, withDestinationURL: linked)
        let withoutWorkspace = await history.read(from: root)
        XCTAssertNil(withoutWorkspace.records.first?.workspace)
        XCTAssertEqual(withoutWorkspace.records.count, 1)
    }
}

extension DeveloperDirectoryTests {
    @MainActor func testDocumentLookupIsExplicitAndDoesNotReplaceManualSelection() async throws {
        let name = "QifuTests.DocumentsAccess." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let center = TaskCenter(defaults: defaults)
        XCTAssertEqual(center.documentsAccess, .idle)
        XCTAssertTrue(center.needsDocuments)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        center.setDirectory(temporary, manual: true)
        XCTAssertFalse(center.needsDocuments)
        await center.requestDocuments { XCTFail("Manual selection must stay in effect"); return true }
        XCTAssertEqual(center.root.path, temporary.standardizedFileURL.path)
        center.useAutomaticDirectory()
        await center.requestDocuments { BuildDiscovery.requestDocuments(temporary) }
        XCTAssertEqual(center.documentsAccess, .blocked)
        XCTAssertTrue(center.needsDocuments)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        await center.requestDocuments { BuildDiscovery.requestDocuments(temporary) }
        XCTAssertEqual(center.documentsAccess, .allowed)
        XCTAssertFalse(center.needsDocuments)
        XCTAssertFalse(center.usesCustomDirectory)
        XCTAssertEqual(center.root.path, BuildHistory.defaultDirectory.standardizedFileURL.path)
    }
}
