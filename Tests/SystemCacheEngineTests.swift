import Foundation
import XCTest

@testable import Qifu

/// No test starts osascript, asks for authorization or refreshes a real cache.
final class SystemCacheEngineTests: XCTestCase {
    func testAuthorizationAndExitCodesAreDistinct() {
        for code in [-128, -60006] {
            XCTAssertEqual(SystemCacheResult.parse("\(code)\n", exited: true), .cancelled)
        }
        for code: Int32 in [-60005, -60007, -1743] {
            let result = SystemCacheResult.parse(String(code), exited: true)
            XCTAssertEqual(result, .denied(code))
            XCTAssertTrue(result.errorDetail?.contains(String(code)) == true)
        }
        XCTAssertEqual(SystemCacheResult.parse("-1712", exited: true), .timedOut)
        XCTAssertEqual(SystemCacheResult.parse("-60031", exited: true), .runnerFailed(-60031))
        XCTAssertEqual(SystemCacheResult.parse("1", exited: true), .failed(1))
        XCTAssertEqual(SystemCacheResult.parse("8", exited: true), .failed(8))
        XCTAssertEqual(SystemCacheResult.parse("0", exited: true), .failed(0))
        XCTAssertEqual(SystemCacheResult.parse("completed\n", exited: true), .completed)
        XCTAssertEqual(SystemCacheResult.parse("completed", exited: false), .failed(nil))
    }

    func testReplyIsBoundedEvenWhenWriterIsStillOpen() throws {
        let pipe = Pipe()
        XCTAssertEqual(SystemCacheEngine.readReply(from: pipe.fileHandleForReading), .failed(nil))
        try pipe.fileHandleForWriting.write(contentsOf: Data("completed\n".utf8))
        XCTAssertEqual(SystemCacheEngine.readReply(from: pipe.fileHandleForReading), .completed)
        try pipe.fileHandleForWriting.write(contentsOf: Data(("completed" + String(repeating: " ", count: 80)).utf8))
        XCTAssertEqual(SystemCacheEngine.readReply(from: pipe.fileHandleForReading), .failed(nil))
    }

    func testUntrustedReplyNeverAppearsInMessage() {
        for input in ["", "completed\nprivate-path", "user: private-path", "999999999999999999999"] {
            let result = SystemCacheResult.parse(input, exited: true)
            XCTAssertEqual(result, .failed(nil))
            XCTAssertNil(result.errorDetail)
            XCTAssertFalse((result.title + result.explanation).contains("private-path"))
        }
    }

    func testTimeoutDoesNotCollectOrRetry() async {
        var stops = 0
        var reads = 0
        let result = await SystemCacheEngine.waitForReply(
            timeout: .milliseconds(5), running: { true }, stop: { stops += 1 }
        ) {
            reads += 1
            return .completed
        }
        XCTAssertEqual(result, .timedOut)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(reads, 0)
    }

    func testChildThatHasAlreadyExitedIsCollectedExactlyOnce() async {
        var reads = 0
        let result = await SystemCacheEngine.waitForReply(
            timeout: .zero, running: { false }, stop: { XCTFail("Child has exited") }
        ) {
            reads += 1
            return .runnerFailed(1)
        }
        XCTAssertEqual(result, .runnerFailed(1))
        XCTAssertEqual(reads, 1)
    }

    func testInterruptedWaitDoesNotClaimSuccessOrUserDenial() async {
        let task = Task {
            await SystemCacheEngine.waitForReply(timeout: .seconds(120), running: { true }, stop: {}) {
                XCTFail("Interrupted child should not produce an attributed result")
                return .completed
            }
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .failed(nil))
    }
}
