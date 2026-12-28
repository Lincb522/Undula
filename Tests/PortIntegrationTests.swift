import Darwin
import XCTest

@testable import Qifu

final class PortIntegrationTests: XCTestCase {
    func testFindsOwnEphemeralLoopbackListener() async throws {
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return XCTFail("无法创建测试套接字") }
        defer { _ = Darwin.close(listener) }

        var local = sockaddr_in()
        let size = MemoryLayout<sockaddr_in>.size
        local.sin_len = UInt8(size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        local.sin_port = 0
        let bound = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(size))
            }
        }
        guard bound == 0 else { return XCTFail("无法绑定本机回环地址") }
        guard Darwin.listen(listener, 1) == 0 else { return XCTFail("无法监听测试端口") }

        var length = socklen_t(size)
        let status = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listener, $0, &length)
            }
        }
        guard status == 0, local.sin_port != 0 else { return XCTFail("无法读取系统分配的测试端口") }

        let port = UInt16(bigEndian: local.sin_port)
        let pid = getpid()
        let result = try await LocalPorts.load()
        let own = try XCTUnwrap(result.rows.first {
            $0.pid == pid && $0.port == port && $0.family == .ipv4 && $0.host == "127.0.0.1"
        }, "未找到本测试进程的监听端口")
        XCTAssertEqual(own.loopback, "127.0.0.1:\(port)")
    }
}
