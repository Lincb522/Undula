import Darwin
import Foundation
import XCTest

@testable import Qifu

final class CleanupTests: XCTestCase {
    private let fm = FileManager.default
    private let directory = FileManager.default.temporaryDirectory
        .resolvingSymlinksInPath()
        .appendingPathComponent("QifuCleanupTests-" + UUID().uuidString, isDirectory: true)
    private let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    private var engine: CleanupEngine {
        CleanupEngine(library: directory.appendingPathComponent("Library", isDirectory: true))
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { [directory] in
            try FileManager.default.removeItem(at: directory)
        }
    }

    // Set both timestamps explicitly. File creation, reads and filesystem mount
    // options should not determine whether a fixture meets the age requirement.
    private func dates(_ url: URL, access: Int = -60, modified: Int = -60) throws {
        let epoch = Int(cutoff.timeIntervalSince1970)
        let times = [
            timeval(tv_sec: epoch + access, tv_usec: 0),
            timeval(tv_sec: epoch + modified, tv_usec: 0),
        ]
        guard Darwin.utimes(url.path, times) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @discardableResult
    private func create(_ path: String, content: String = "stale") throws -> URL {
        let url = directory.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .withoutOverwriting)
        try dates(url)
        return url
    }

    private func assertSkipped(_ files: [StaleFile], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(files.isEmpty, file: file, line: line)
        let report = engine.trash(
            files, cutoff: cutoff,
            move: { url in
                XCTFail("Unexpected move of \(url.lastPathComponent)", file: file, line: line)
            })
        XCTAssertEqual(report.skipped, files, file: file, line: line)
        XCTAssertTrue(report.moved.isEmpty, file: file, line: line)
        XCTAssertTrue(report.errors.isEmpty, file: file, line: line)
    }

    func testScanRecognizesOnlyEligibleFilesInAllThreeLocations() throws {
        let derived = "Library/Developer/Xcode/DerivedData/Project-abc"
        let log = try create("Library/Logs/App/archive.log.gz", content: "log")
        let cache = try create("Library/Caches/com.example.Reader/old.cache", content: "cache")
        let response = try create("Library/Caches/com.example.Reader/fsCachedData/\(UUID().uuidString)")
        let object = try create("\(derived)/Build/Intermediates.noindex/Debug/arm64/Foo.o", content: "object")
        try create("Library/Logs/App/empty.log", content: "")
        for path in [
            "Library/Logs/README.md", "Library/Logs/.hidden.log", "Library/Logs/.private/debug.log",
            "Library/Caches/Backup.app/Contents/file.tmp", "Library/Caches/loose.tmp",
            "Library/Caches/com.example.Reader/db.sqlite",
            "Library/Caches/com.example.Reader/preferences.plist",
            "Library/Caches/com.example.Reader/fsCachedData/notes",
            "\(derived)/Build/Products/Debug/Bar.o", "\(derived)/SourcePackages/checkout/Code.o",
            "\(derived)/Build/Intermediates.noindex/Source.swift", "Library/Documents/personal.log",
        ] {
            try create(path)
        }

        let result = try engine.scan(cutoff: cutoff)
        XCTAssertFalse(result.limited)
        XCTAssertEqual(result.inaccessible, 0)
        XCTAssertEqual(result.files.count, 4)
        XCTAssertEqual(Set(result.files.filter { $0.kind == .logs }.map(\.url)), [log])
        XCTAssertEqual(Set(result.files.filter { $0.kind == .caches }.map(\.url)), [cache, response])
        XCTAssertEqual(Set(result.files.filter { $0.kind == .builds }.map(\.url)), [object])
        XCTAssertEqual(result.files.map(\.size), [6, 5, 5, 3])
    }

    @MainActor
    func testOnlySelectedFilesAreSubmittedToInjectedMove() throws {
        let selected = try create("Library/Logs/App/old.log")
        let keep = try create("Library/Caches/App/keep.cache")
        let files = try engine.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 2)
        let store = CleaningStore()
        store.files = files
        XCTAssertTrue(store.picked.isEmpty)
        store.selected.insert(try XCTUnwrap(files.first { $0.url == selected }).id)
        XCTAssertEqual(store.picked.map(\.url), [selected])

        let destination = directory.appendingPathComponent("moved.log")
        let report = engine.trash(
            store.picked, cutoff: cutoff,
            move: { url in
                guard url == selected else { throw CocoaError(.fileWriteNoPermission) }
                try fm.moveItem(at: url, to: destination)
            })
        XCTAssertEqual(report.moved, store.picked)
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(report.errors.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: selected.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data("stale".utf8))
        XCTAssertEqual(try Data(contentsOf: keep), Data("stale".utf8))
    }

    func testScanRejectsSymlinksHardLinksAndLinkedCategoryRoots() throws {
        let target = try create("outside/App/target.tmp")
        let log = try create("Library/Logs/App/linked.log")
        try fm.linkItem(at: log, to: directory.appendingPathComponent("copy.log"))
        try fm.createSymbolicLink(
            at: engine.root(.logs).appendingPathComponent("link.log"), withDestinationURL: target)
        try create("outside/App/target.log")
        try fm.createSymbolicLink(
            at: engine.root(.logs).appendingPathComponent("nested"),
            withDestinationURL: target.deletingLastPathComponent())
        try fm.createSymbolicLink(
            at: engine.root(.caches), withDestinationURL: directory.appendingPathComponent("outside"))

        let result = try engine.scan(cutoff: cutoff)
        XCTAssertTrue(result.files.isEmpty)
        XCTAssertGreaterThanOrEqual(result.inaccessible, 1)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
    }

    func testAgeRequiresBothAccessAndModificationBeforeCutoff() throws {
        let eligible = try create("Library/Logs/old.log")
        for (name, access, modified) in [
            ("read", 1, -60), ("modified", -60, 1),
            ("read-on-boundary", 0, -60), ("written-on-boundary", -60, 0),
        ] {
            let url = try create("Library/Logs/\(name).log")
            try dates(url, access: access, modified: modified)
        }
        let files = try engine.scan(cutoff: cutoff).files
        XCTAssertEqual(files.map(\.url), [eligible])
        try dates(eligible, access: 5)
        assertSkipped(files)
    }

    func testAccessWithinCutoffSecondRetainsSubsecondPrecision() throws {
        let early = try create("Library/Logs/earlier.log")
        let late = try create("Library/Logs/later.log")
        let epoch = Int(cutoff.timeIntervalSince1970)
        for (url, micros) in [(early, Int32(250_000)), (late, Int32(750_000))] {
            let times = [timeval(tv_sec: epoch, tv_usec: micros), timeval(tv_sec: epoch - 60, tv_usec: 0)]
            XCTAssertEqual(Darwin.utimes(url.path, times), 0)
        }
        let found = try engine.scan(cutoff: cutoff.addingTimeInterval(0.5)).files
        XCTAssertEqual(found.map(\.url), [early])
    }

    func testSameNameReplacementAndSameSizeRewriteAreSkippedEvenWithOldDates() throws {
        let replaced = try create("Library/Logs/replaced.log")
        let rewritten = try create("Library/Logs/rewritten.log")
        let other = try create("staged.log", content: "other")
        let files = try engine.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 2)
        try fm.moveItem(at: replaced, to: directory.appendingPathComponent("original.log"))
        try fm.moveItem(at: other, to: replaced)
        let handle = try FileHandle(forWritingTo: rewritten)
        try handle.write(contentsOf: Data("fresh".utf8))
        try handle.close()
        try dates(rewritten)
        assertSkipped(files)
        XCTAssertEqual(try Data(contentsOf: replaced), Data("other".utf8))
        XCTAssertEqual(try Data(contentsOf: rewritten), Data("fresh".utf8))
    }

    func testAddedLinksAndRedirectedParentAreSkippedAfterScan() throws {
        let nested = try create("Library/Logs/Nested/original.log")
        let hard = try create("Library/Logs/hard.log")
        let symlink = try create("Library/Logs/link.log")
        let files = try engine.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 3)
        try fm.linkItem(at: hard, to: directory.appendingPathComponent("linked.log"))
        let elsewhere = directory.appendingPathComponent("other.log")
        try fm.moveItem(at: symlink, to: elsewhere)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: elsewhere)
        // The same inode is reachable through the old URL, but its parent is now a link.
        let parent = nested.deletingLastPathComponent()
        let redirected = directory.appendingPathComponent("redirected", isDirectory: true)
        try fm.moveItem(at: parent, to: redirected)
        try fm.createSymbolicLink(at: parent, withDestinationURL: redirected)
        assertSkipped(files)
    }

    func testMoveFailuresAreReportedAndRemainingItemsStillRun() throws {
        for index in 0..<8 { try create("Library/Logs/item-\(index).log") }
        let files = try engine.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 8)
        let last = try XCTUnwrap(files.last)
        var attempted = [URL]()
        let report = engine.trash(
            files, cutoff: cutoff,
            move: { url in
                attempted.append(url)
                guard url == last.url else { throw CocoaError(.fileWriteNoPermission) }
            })
        XCTAssertEqual(attempted, files.map(\.url))
        XCTAssertEqual(report.moved, [last])
        XCTAssertEqual(report.skipped, Array(files.dropLast()))
        XCTAssertEqual(report.errors.count, 5)
        for (error, item) in zip(report.errors, files) {
            XCTAssertTrue(error.contains(item.relative))
        }
    }

    func testChosenRootReplacesOnlyDerivedDataAndPreservesTheBuildAllowlist() throws {
        let libraryObject = try create(
            "Library/Developer/Xcode/DerivedData/Default/Build/Intermediates.noindex/old.o")
        let log = try create("Library/Logs/example/old.log")
        let cache = try create("Library/Caches/example/old.cache")
        let location = "工作盘/构建 缓存"
        let relative = "Example-aa/Build/Intermediates.noindex/Debug"
        let allowed = try create("\(location)/\(relative)/Sources.swiftdeps")
        let base = directory.appendingPathComponent(location, isDirectory: true)
        for name in [
            "\(relative)/Code.swift", "\(relative)/Info.plist", "\(relative)/.hidden.o",
            "Example-aa/SourcePackages/Foo.o", "Example-aa/Build/Products/App.o",
            "Example-aa/Build/Logs/Link.o", "Example-aa/Logs/Build/Build.xcactivitylog",
            "Build/Intermediates.noindex/WrongDepth.o", "Archive.app/Build/Intermediates.noindex/Package.o",
        ] {
            try create("\(location)/\(name)")
        }
        let selected = try engine.selectingBuilds(base)
        XCTAssertEqual(selected.root(.builds).path, base.path)
        XCTAssertEqual(selected.root(.caches), engine.root(.caches))
        XCTAssertEqual(selected.root(.logs), engine.root(.logs))
        let report = try selected.scan(cutoff: cutoff)
        XCTAssertEqual(Set(report.files.map(\.url)), [log, cache, allowed])
        let customObject = try XCTUnwrap(report.files.first { $0.kind == .builds })
        var submitted = [URL]()
        let moved = selected.trash([customObject], cutoff: cutoff, move: { submitted.append($0) })
        XCTAssertEqual(submitted, [allowed])
        XCTAssertEqual(moved.moved, [customObject])
        let restored = selected.defaultBuilds()
        XCTAssertEqual(Set(try restored.scan(cutoff: cutoff).files.map(\.url)), [libraryObject, log, cache])
        XCTAssertEqual(
            restored.trash([customObject], cutoff: cutoff, move: { _ in XCTFail() }).skipped, [customObject])
    }

    func testFolderPickerRejectsWrongDepthLinksAndMissingDirectories() throws {
        let valid = directory.appendingPathComponent("Valid", isDirectory: true)
        try create("Valid/App/Build/Intermediates.noindex/stale.o")
        try create("Misleading/Project/Build/Products/object.o")
        try create("Archive.app/Project/Build/Intermediates.noindex/stale.o")
        try create("Links/Project/Note.txt")
        try fm.createSymbolicLink(at: directory.appendingPathComponent("Alias"), withDestinationURL: valid)
        try fm.createSymbolicLink(
            at: directory.appendingPathComponent("Links/Project/Build"),
            withDestinationURL: valid.appendingPathComponent("App/Build"))
        for name in ["Misleading", "Valid/App", "Alias", "Links", "Archive.app"] {
            XCTAssertThrowsError(try engine.selectingBuilds(directory.appendingPathComponent(name)), name)
        }
        XCTAssertThrowsError(try engine.selectingBuilds(directory.appendingPathComponent("NotMounted"))) { error in
            XCTAssertEqual(error as? CleanupFolderProblem, .unreadable)
        }
    }

    func testReplacingRootCannotReauthorizeTheSameProjectOrFile() throws {
        let base = directory.appendingPathComponent("BuildData", isDirectory: true)
        let detached = directory.appendingPathComponent("Detached", isDirectory: true)
        let file = try create("BuildData/P/Build/Intermediates.noindex/Debug/file.o")
        try create("Library/Developer/Xcode/DerivedData/Default/Build/Intermediates.noindex/old.o")
        let selected = try engine.selectingBuilds(base)
        let files = try selected.scan(cutoff: cutoff).files
        XCTAssertEqual(files.map(\.url), [file])
        try fm.moveItem(at: base, to: detached)
        let missing = try selected.scan(cutoff: cutoff)
        XCTAssertTrue(missing.files.isEmpty)
        XCTAssertEqual(missing.inaccessible, 1)
        XCTAssertTrue(missing.notices.first?.contains("Xcode") == true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        try fm.moveItem(at: detached.appendingPathComponent("P"), to: base.appendingPathComponent("P"))
        let changed = try selected.scan(cutoff: cutoff)
        XCTAssertTrue(changed.files.isEmpty)
        XCTAssertTrue(changed.notices.first?.contains("更换") == true)
        XCTAssertEqual(selected.trash(files, cutoff: cutoff, move: { _ in XCTFail() }).skipped, files)
        let reselected = try engine.selectingBuilds(base)
        XCTAssertEqual(reselected.trash(files, cutoff: cutoff, move: { _ in XCTFail() }).skipped, files)
        XCTAssertEqual(try reselected.scan(cutoff: cutoff).files.map(\.url), [file])
    }

    func testCustomScopeStillChecksLinksAndSameNameReplacementsAtMoveTime() throws {
        let branch = "Custom/App/Build/Intermediates.noindex/"
        let first = try create(branch + "first.o")
        let second = try create(branch + "second.o")
        let replacement = try create("Replacement.o")
        let selected = try engine.selectingBuilds(directory.appendingPathComponent("Custom"))
        let files = try selected.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 2)
        try fm.moveItem(at: first, to: directory.appendingPathComponent("original.o"))
        try fm.moveItem(at: replacement, to: first)
        try fm.linkItem(at: second, to: directory.appendingPathComponent("hardlink.o"))
        let report = selected.trash(files, cutoff: cutoff, move: { _ in XCTFail() })
        XCTAssertEqual(report.skipped, files)
        XCTAssertTrue(report.moved.isEmpty)
    }

    @MainActor func testEditingScopeClearsSelectionWithoutPersistingOrChangingAnotherStore() throws {
        let base = directory.appendingPathComponent("Custom")
        try create("Custom/P/Build/Intermediates.noindex/stale.o")
        let selected = try engine.selectingBuilds(base)
        let store = CleaningStore(engine: selected)
        let files = try selected.scan(cutoff: cutoff).files
        store.files = files
        store.selected = Set(files.map(\.id))
        store.confirmed = files
        store.scanned = true
        store.filter = .builds
        store.reset()
        XCTAssertFalse(store.scanned)
        XCTAssertTrue(store.files.isEmpty && store.confirmed.isEmpty && store.selected.isEmpty)
        XCTAssertNil(store.filter)
        XCTAssertEqual(store.buildDirectory?.path, base.path)
        XCTAssertNil(CleaningStore(engine: engine).buildDirectory)
        store.restoreBuildDirectory()
        XCTAssertNil(store.buildDirectory)
    }

    func testRevokedReadAccessIsReportedAndDoesNotFallBackToTheDefault() throws {
        try XCTSkipIf(getuid() == 0, "Permission checks require an unprivileged test user.")
        let base = directory.appendingPathComponent("Custom")
        try create("Custom/P/Build/Intermediates.noindex/example.o")
        try create("Library/Developer/Xcode/DerivedData/Default/Build/Intermediates.noindex/keep.o")
        let selected = try engine.selectingBuilds(base)
        let files = try selected.scan(cutoff: cutoff).files
        XCTAssertEqual(files.count, 1)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: base.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path) }
        XCTAssertThrowsError(try engine.selectingBuilds(base)) { error in
            XCTAssertEqual(error as? CleanupFolderProblem, .unreadable)
        }
        let report = try selected.scan(cutoff: cutoff)
        XCTAssertTrue(report.files.isEmpty)
        XCTAssertEqual(report.inaccessible, 1)
        XCTAssertTrue(report.notices.first?.contains("不可读") == true)
        XCTAssertEqual(selected.trash(files, cutoff: cutoff, move: { _ in XCTFail() }).skipped, files)
    }
}

extension CleanupTests {
    @MainActor func testFirstScanListsEightDayOldCachesButKeepsRecentOnes() async throws {
        let older = try create("Library/Caches/fixture/old.cache")
        let fresh = try create("Library/Caches/fixture/new.cache")
        for (file, days) in [(older, 8), (fresh, 2)] {
            let stamp = timeval(tv_sec: Int(Date().timeIntervalSince1970) - days * 86400, tv_usec: 0)
            XCTAssertEqual(utimes(file.path, [stamp, stamp]), 0)
        }
        let store = CleaningStore(engine: engine)
        store.scan()
        while store.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.files.map(\.url), [older])
        XCTAssertTrue(store.selected.isEmpty)
    }

    func testSingleVerifiedProjectScopeFindsOnlyItsOwnIntermediates() throws {
        let name = "Documents/Custom/Project"
        let object = try create(name + "/Build/Intermediates.noindex/Debug/foo.o")
        try create(name + "/Logs/Build/LogStoreManifest.plist")
        try create(name + "/info.plist")
        try create(name + "/Sources/t.swift")
        try create(name + "/Build/Products/foo.o")
        try create("Documents/Custom/Unrelated/Build/Intermediates.noindex/bar.o")
        let project = directory.appendingPathComponent(name, isDirectory: true)
        let selected = try engine.selectingBuilds(project)
        XCTAssertEqual(try selected.scan(cutoff: cutoff).files.map(\.url), [object])
    }
}

extension CleanupTests {
    func testAutomaticProjectScanStaysInsideVerifiedIntermediatesAndMovesOnlyChosenFile() throws {
        let name = "Documents/Dev/Project"
        let project = directory.appendingPathComponent(name, isDirectory: true)
        let sibling = directory.appendingPathComponent("Documents/Other", isDirectory: true)
        let object = try create(name + "/Build/Intermediates.noindex/arm64/compiled.o")
        let source = try create(name + "/Program.swift")
        let key = try create(name + "/info.plist")
        try create(name + "/Logs/Test/LogStoreManifest.plist")
        try create("Documents/Other/Build/Intermediates.noindex/accidental.o")
        let second = try create(name + "/Build/Intermediates.noindex/arm64/second.o")
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        let found = CleanupEngine(library: library, discover: { [project, project, sibling] })
        let report = try found.scan(cutoff: cutoff)
        XCTAssertEqual(report.buildCount, 1)
        XCTAssertEqual(Set(report.files.map(\.url)), [object, second])
        let match = try XCTUnwrap(report.files.first { $0.url == object })
        let destination = directory.appendingPathComponent("Bin")
        let result = found.trash([match], cutoff: cutoff, move: { try self.fm.moveItem(at: $0, to: destination) })
        XCTAssertEqual(result.moved.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: destination.path))
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        try fm.removeItem(at: key)
        let other = try XCTUnwrap(report.files.first { $0.url == second })
        let refused = found.trash([other], cutoff: cutoff, move: { _ in XCTFail("Lost project identity") })
        XCTAssertEqual(refused.skipped, [other])
    }

    func testActiveChromeExcludedWithoutBlockingOtherCache() throws {
        let chrome = try create("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/0123456789abcdef_0")
        let cache = try create("Library/Caches/com.example/app.cache")
        try create("Library/Caches/Google/Chrome/Default/Service Worker/unrelated.tmp")
        let report = try engine.scan(cutoff: cutoff)
        XCTAssertEqual(Set(report.files.map(\.url)), [chrome, cache])
        let moves = engine.trash(report.files, cutoff: cutoff, chromeRunning: { true }) { url in
            XCTAssertEqual(url, cache)
        }
        XCTAssertEqual(moves.skipped.map(\.url), [chrome])
        XCTAssertEqual(moves.moved.map(\.url), [cache])
        XCTAssertFalse(moves.errors.isEmpty)
    }

    @MainActor func testSwitchAgeClearsSelectionAndRescansThenCancellationStaysCancelled() async throws {
        let cache = try create("Library/Caches/Test/example.cache")
        let stamp = timeval(tv_sec: Int(Date().timeIntervalSince1970)-2*86400, tv_usec: 0)
        XCTAssertEqual(utimes(cache.path, [stamp, stamp]), 0)
        let store = CleaningStore(engine: engine)
        store.scan()
        while store.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertGreaterThan(store.checked, 0)
        store.changeDays(1)
        while store.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.files.map(\.url), [cache])
        store.selected.insert(try XCTUnwrap(store.files.first?.id))
        XCTAssertEqual(store.picked.count, 1)
        store.changeDays(30)
        store.cancel()
        while store.running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(store.picked.isEmpty && store.files.isEmpty)
        XCTAssertFalse(store.scanned)
    }
}
