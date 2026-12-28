import Foundation
import XCTest
@testable import Qifu

final class LocalPortsTests: XCTestCase {
    private func record(_ fields: String...) -> String {
        fields.joined(separator: "\0") + "\0\n"
    }

    private func file(_ endpoint: String, family: String = "IPv4") -> String {
        record("f9", "t" + family, "PTCP", "n" + endpoint, "TST=LISTEN")
    }

    private func parse(_ text: String) throws -> LocalPorts.Result {
        try LocalPorts.parse(Data(text.utf8), uid: 501)
    }

    func testCommandOnlySelectsListeningTCPForOneUID() {
        XCTAssertEqual(LocalPorts.arguments(uid: 501),
                       ["-nP", "-a", "-u", "501", "-iTCP", "-sTCP:LISTEN", "-FpcuftPnT0"])
    }

    func testMultipleDescriptorsAndFamiliesPreserveProcessAndDeduplicate() throws {
        let app = record("p110", "cWeb Server", "u501")
        let output = app + file("*:8080") + file("*:8080") + file("*:8080", family: "IPv6")
            + record("p200", "u501", "c测试") + file("[::1]:3000", family: "IPv6")
        let result = try parse(output)
        XCTAssertNil(result.warning)
        XCTAssertEqual(result.rows.map(\.pid), [200, 110, 110])
        XCTAssertEqual(result.rows.map(\.name), ["测试", "Web Server", "Web Server"])
        XCTAssertEqual(result.rows.map(\.family), [.ipv6, .ipv4, .ipv6])
        XCTAssertEqual(result.rows.compactMap(\.loopback), ["[::1]:3000", "127.0.0.1:8080", "[::1]:8080"])
    }

    func testBoundAddressIsNotOfferedAsLoopback() throws {
        let output = record("p110", "cTest", "u501") + file("127.0.0.2:8000") + file("0.0.0.0:8001")
            + file("192.0.2.1:8002") + file("[fe80::1%en0]:8003", family: "IPv6")
            + file("[::]:8004", family: "IPv6") + file("[0:0:0:0:0:0:0:1]:8005", family: "IPv6")
        let rows = try parse(output).rows
        XCTAssertEqual(rows.map(\.loopback), ["127.0.0.2:8000", "127.0.0.1:8001", nil, nil, "[::1]:8004", "[::1]:8005"])
    }

    func testUntrustedOrMissingIdentityDoesNotReusePreviousProcess() throws {
        let output = record("p101", "cOwner", "u501") + file("*:8081")
            + record("p102", "cOther", "u502") + file("*:8082")
            + record("p103", "cMissing") + file("*:8083")
            + record("p104", "cBroken\nname", "u501") + file("*:8084")
        let result = try parse(output)
        XCTAssertNotNil(result.warning)
        XCTAssertEqual(result.rows.map(\.pid), [101])
        XCTAssertThrowsError(try parse(record("p88", "cOther", "u502") + file("*:8088")))
    }

    func testRejectsPeersNonListenersMissingFieldsAndBrokenPorts() throws {
        let app = record("p124", "cDemo", "u501")
        let invalid = [
            file("127.0.0.1:9000->127.0.0.1:7000"), file("localhost:80"), file("*:70000"), file("*:0"),
            file("[::1]:3000"), file("127.0.0.1:3000", family: "IPv6"),
            record("f8", "tIPv4", "PUDP", "n*:3124", "TST=LISTEN"),
            record("f8", "tIPv4", "PTCP", "n*:3124", "TST=ESTABLISHED"),
            record("f8", "tIPv4", "PTCP", "n*:3124"),
            "f8\0tIPv4\0PTCP\0n*:3124\0TST=LISTEN"
        ]
        for item in invalid { XCTAssertThrowsError(try parse(app + item)) }
        let partial = try parse(app + file("*:3001") + invalid.joined())
        XCTAssertEqual(partial.rows.map(\.port), [3001])
        XCTAssertEqual(partial.warning, .malformed)
    }

    func testEmptySelectionIsDistinctFromPermissionsOrFailure() throws {
        XCTAssertTrue(try LocalPorts.parse(Data(), status: 1, uid: 501).rows.isEmpty)
        XCTAssertThrowsError(try LocalPorts.parse(Data(), errors: Data("Operation not permitted".utf8), status: 1, uid: 501)) {
            XCTAssertEqual($0 as? LocalPorts.Failure, .denied)
        }
        XCTAssertThrowsError(try LocalPorts.parse(Data(), status: 2, uid: 501))
    }

    func testSearchByExactPortProcessAndPID() throws {
        let rows = try parse(record("p121", "cNode", "u501") + file("*:3000")
                             + record("p122", "cServer", "u501") + file("*:13000")).rows
        XCTAssertEqual(LocalPort.filtered(rows, by: ":3000").map(\.pid), [121])
        XCTAssertEqual(LocalPort.filtered(rows, by: "3000").count, 2)
        XCTAssertEqual(LocalPort.filtered(rows, by: " node ").map(\.port), [3000])
        XCTAssertEqual(LocalPort.filtered(rows, by: "122").map(\.name), ["Server"])
    }
}
