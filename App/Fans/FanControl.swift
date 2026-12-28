import AppKit
import CryptoKit
import Darwin
import Foundation

extension FanProbe {
    /// A common target must fit *all* fans without reducing any observed
    /// automatic target or measured speed. No estimate for missing sensors.
    var selectable: ClosedRange<Int>? {
        guard automatic else { return nil }
        var lower = 1
        var upper = Int.max
        for fan in fans {
            guard let low = fan.minimum, let high = fan.maximum, low > 0, high > low,
                let actual = fan.rpm, let target = fan.target
            else { return nil }
            lower = max(lower, low, actual, target)
            upper = min(upper, high)
        }
        return lower <= upper ? lower...upper : nil
    }

    var automatic: Bool { !fans.isEmpty && fans.allSatisfy { $0.source == .system } }

    func tracking(_ rpm: Int) -> Bool {
        !fans.isEmpty
            && fans.allSatisfy { fan in
                guard fan.source == .manual, let actual = fan.rpm, let target = fan.target else { return false }
                return abs(target - rpm) <= 10 && abs(actual - rpm) <= max(70, rpm / 20)
            }
    }
}

enum FanDuration: Int, CaseIterable, Sendable {
    /// No preset stop time. The parent and daemon still supervise every hold.
    case continuous = 0
    case one = 1
    case three = 3
    case five = 5
}

/// The CLI's "set" is a permanent, unsupervised hold. Speak the published
/// v1 *supervised* protocol instead. No subprocess is launched from any
/// third-party path. The daemon requires its registered user and a heartbeat.
/// https://github.com/macfanpro/macfanpro/tree/v0.2.3.68/Sources/MacFanProCore
enum FanBridge {
    static let version = "0.2.3.68"
    static let tool = "/usr/local/bin/macfanpro"
    static let label = "io.github.macfanpro.daemon"
    static let socketPath = "/var/run/macfanpro.sock"
    static let appID = "io.github.macfanpro.app"

    enum Issue: String, Error {
        case missing = "未安装 MacFanPro 后台服务。"
        case incomplete = "缺少服务程序或启动配置。"
        case owner = "后台服务由其他账户配置。"
        case incompatible = "后台服务版本与已验证版本不一致。"
        case temperatureMissing = "无法确认 CPU 或 GPU 温度。"
        case helper = "缺少可用的内置监护进程。"
        case identity = "安装文件或服务身份未通过核验。"
        case offline = "无法连接 MacFanPro 后台服务。"
        case occupied = "风扇已有其他控制来源，请先恢复系统自动。"
        case menu = "请退出 MacFanPro 菜单栏应用，保留后台服务。"
        case refused = "后台服务未确认该指令。"
        case thermal = "热负载过高，已暂停调速。"
    }

    struct State: Decodable, Equatable {
        let command: String?
        let owner: String
        let safetySuspended: Bool
        var idle: Bool { owner == "none" && command == nil && !safetySuspended }
        func owns(_ rpm: Int) -> Bool { owner == "app" && command == "set \(rpm)" }
    }

    enum Verb: String, Encodable {
        case version, state, status, set, heartbeat
        case release = "auto-if-app"
    }

    struct Query: Encodable {
        let v = 1
        let oneshot = false
        let verb: Verb
        let rpm: Int?
    }

    struct Reply: Decodable {
        let v: Int
        let ok: Bool
        let version: String?
        let state: State?
        let statusJSON: String?
        let appliedRPM: Int?
    }

    static var otherAppOpen: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty
    }

    // The publisher currently uses ad-hoc signatures. Pin the two official
    // release v0.2.3.68 CLI binaries (archive/bin and app/Contents/Helpers).
    // The daemon is this very executable, installed as root by the vendor.
    static func supportedBinary(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return hash == "48919c27df527aa1aa908562f603ff7230141a696daa4c43c04a82fabc20be6d"
            || hash == "f11bae3fbeba1c7d29c507bd20913ee40818ce8bb9d1290cb1616ebfb955616b"
    }

    static func validateInstallation() throws {
        let plist = "/Library/LaunchDaemons/\(label).plist"
        let uid = getuid()
        guard uid != 0, geteuid() == uid else { throw Issue.identity }
        var missing = 0
        for file in [tool, plist] {
            var attrs = stat()
            if lstat(file, &attrs) != 0 {
                guard errno == ENOENT else { throw Issue.identity }
                missing += 1
                continue
            }
            guard attrs.st_uid == 0, attrs.st_mode & S_IFMT == S_IFREG,
                attrs.st_mode & 0o6022 == 0, attrs.st_size > 0, attrs.st_size < 16_777_216,
                URL(fileURLWithPath: file).resolvingSymlinksInPath().path == file
            else { throw Issue.identity }
        }
        guard missing == 0 else { throw missing == 2 ? Issue.missing : Issue.incomplete }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plist)),
            let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            config["Label"] as? String == label,
            let arguments = config["ProgramArguments"] as? [String],
            arguments.count == 4, arguments.prefix(3).elementsEqual([tool, "daemon", "--owner-uid"]),
            uid_t(arguments[3]) != nil,
            config["KeepAlive"] as? Bool == true,
            supportedBinary(URL(fileURLWithPath: tool))
        else { throw Issue.identity }
        guard arguments[3] == String(uid) else { throw Issue.owner }
        guard try send(.version).version == version else { throw Issue.incompatible }
    }

    static func state() throws -> State {
        guard let state = try send(.state).state else { throw Issue.offline }
        return state
    }

    static func checkTemperature() throws {
        guard ProcessInfo.processInfo.thermalState == .nominal else { throw Issue.thermal }
        try validateTemperatures(send(.status).statusJSON)
    }

    static func validateTemperatures(_ text: String?) throws {
        struct Status: Decodable { let temperatures: [String: Double] }
        guard let text, let status = try? JSONDecoder().decode(Status.self, from: Data(text.utf8))
        else { throw Issue.temperatureMissing }
        let sensors = status.temperatures.filter { item in
            ["TC", "Tp", "Te", "TG", "Tg"].contains { item.key.hasPrefix($0) }
        }
        // This product's conservative cutoff, not Apple's thermal limit.
        guard !sensors.isEmpty, sensors.values.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw Issue.temperatureMissing
        }
        guard sensors.values.allSatisfy({ $0 < 80 }) else { throw Issue.thermal }
    }

    /// SO_SNDTIMEO and SO_RCVTIMEO do not bound connect(). A stalled
    /// service must not strand the guard or the sampling queue.
    private static func connectToService(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Issue.offline }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: socketPath.utf8) }
        let length = socklen_t(addr.sun_len)
        let deadline = DispatchTime.now() + .seconds(2)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        if result != 0 {
            guard errno == EINPROGRESS || errno == EINTR else { throw Issue.offline }
            while true {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline.uptimeNanoseconds else { throw Issue.offline }
                let remaining = deadline.uptimeNanoseconds - now
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let count = Darwin.poll(&descriptor, 1, Int32((remaining + 999_999) / 1_000_000))
                if count < 0 && errno == EINTR { continue }
                var status: Int32 = 0
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard count > 0, descriptor.revents & Int16(POLLOUT) != 0,
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &status, &size) == 0, status == 0
                else { throw Issue.offline }
                break
            }
        }
        guard fcntl(fd, F_SETFL, flags) == 0 else { throw Issue.offline }
    }

    static func send(_ verb: Verb, rpm: Int? = nil) throws -> Reply {
        var meta = stat()
        guard lstat(socketPath, &meta) == 0 else { throw Issue.offline }
        guard meta.st_uid == getuid(), meta.st_mode & S_IFMT == S_IFSOCK,
            meta.st_mode & 0o077 == 0
        else { throw Issue.identity }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Issue.offline }
        defer { close(fd) }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: verb == .set ? 12 : 2, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0,
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
        else { throw Issue.offline }
        try connectToService(fd)
        var uid = uid_t.max
        var gid = gid_t.max
        var pid: pid_t = 0
        var pidSize = socklen_t(MemoryLayout<pid_t>.size)
        var path = [CChar](repeating: 0, count: 4096)
        guard getpeereid(fd, &uid, &gid) == 0, uid == 0,
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0, pid > 1,
            proc_pidpath(pid, &path, UInt32(path.count)) > 0,
            String(cString: path) == tool
        else { throw Issue.identity }

        let payload = try JSONEncoder().encode(Query(verb: verb, rpm: rpm))
        var count = UInt32(payload.count).bigEndian
        var message = withUnsafeBytes(of: &count) { Data($0) }
        message.append(payload)
        let sent = message.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == message.count else { throw Issue.offline }
        func receive(_ length: Int) throws -> Data {
            var data = Data(count: length)
            let n = data.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, length, MSG_WAITALL) }
            guard n == length else { throw Issue.offline }
            return data
        }
        let bytes = try receive(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        guard (1...65536).contains(bytes) else { throw Issue.offline }
        let response = try JSONDecoder().decode(Reply.self, from: receive(bytes))
        guard response.v == 1 && response.ok else { throw Issue.refused }
        return response
    }
}
