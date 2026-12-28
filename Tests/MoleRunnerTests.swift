import XCTest
@testable import Qifu

final class MoleRunnerTests: XCTestCase {
    private func fixture(
        _ source: String, timeout: Duration = .seconds(6),
        run: (MoleRunner, URL) async throws -> Void
    ) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Test Mole " + UUID().uuidString)
        let temp = root.appendingPathComponent("scratch")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let profile = try XCTUnwrap(Bundle.main.url(forResource: "preview", withExtension: "sb", subdirectory: "Mole"))
        try fm.copyItem(at: profile, to: root.appendingPathComponent("preview.sb"))
        try source.write(to: root.appendingPathComponent("preview.sh"), atomically: true, encoding: .utf8)
        let runner = MoleRunner(resources: root, home: root, tempRoot: temp, timeout: timeout)
        try await run(runner, root)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: temp.path).isEmpty)
    }

    func testIsolatedEnvironmentAndRawLedger() async throws {
        let section = expectation(description: "recognized section")
        try await fixture(#"""
            set -eu
            [[ "$#" == 0 && "$PWD" == "$TMPDIR" && -d "$TMPDIR" && -O "$TMPDIR" ]]
            [[ "$(stat -f '%OLp' "$TMPDIR")" == 700 ]]
            [[ "$PATH" == '/usr/bin:/bin:/usr/sbin:/sbin' && -z "${BASH_ENV:-}" ]]
            if touch "$HOME/outside"; then exit 42; fi
            printf 'Skipped in this preview · Chrome, Xcode\n'
            printf '➤ Browsers\n'
            printf 'cache 1\0two\nlines\0' > items
            """#) { runner, root in
                let data = try await runner.preview {
                    if $0.contains("浏览器") { section.fulfill() }
                }
                XCTAssertEqual(data.deferred, "Chrome, Xcode")
                XCTAssertEqual(data.ledger, Data("cache 1\0two\nlines\0".utf8))
                XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside").path))
            }
        await fulfillment(of: [section], timeout: 1)
    }

    func testEmptyLedgerIsNotMissingOrPartial() async throws {
        try await fixture(": > items") { runner, _ in
            let data = try await runner.preview { _ in }
            XCTAssertTrue(data.ledger.isEmpty)
        }
        for command in ["exit 0", "echo partial > items; exit 3", "ln -s /dev/null items", "mkfifo items",
                        "mkfile -n 33m items"] {
            try await fixture(command) { runner, _ in
                do {
                    _ = try await runner.preview { _ in }
                    XCTFail("Accepted invalid preview")
                } catch is MoleRunner.Failure {}
            }
        }
    }

    func testTimeoutStopsGroupAndCleansPrivateWorkspace() async throws {
        try await fixture("sleep 12 & wait", timeout: .milliseconds(300)) { runner, _ in
            do {
                _ = try await runner.preview { _ in }
                XCTFail("Should have timed out")
            } catch MoleRunner.Failure.timedOut {}
        }
    }

    func testCancellationDuringPreview() async throws {
        try await fixture("printf '➤ Developer tools\\n'; sleep 12 & wait") { runner, _ in
            let started = expectation(description: "started")
            let task = Task {
                try await runner.preview { _ in started.fulfill() }
            }
            await fulfillment(of: [started], timeout: 3)
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
        }
    }
}
