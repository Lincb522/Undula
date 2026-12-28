import Darwin
import Foundation

struct LocalPort: Hashable, Identifiable, Sendable {
    enum Family: String, Sendable {
        case ipv4 = "IPv4", ipv6 = "IPv6"
    }

    let pid: Int32
    let name: String
    let family: Family
    let host: String
    let port: UInt16
    var id: Self { self }
    var address: String {
        loopback ?? (family == .ipv6 ? "[\(host)]:\(port)" : "\(host):\(port)")
    }

    /// This is an address only. Nothing here infers HTTP or contacts the process.
    var loopback: String? {
        switch family {
        case .ipv4:
            if host == "*" || host == "0.0.0.0" { return "127.0.0.1:\(port)" }
            return host.hasPrefix("127.") ? "\(host):\(port)" : nil
        case .ipv6:
            if host == "*" { return "[::1]:\(port)" }
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1 else { return nil }
            let bytes = withUnsafeBytes(of: address) { Array($0) }
            return bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] <= 1 ? "[::1]:\(port)" : nil
        }
    }

    // Parse pasted development addresses locally. No URL is opened or resolved.
    static func exactPort(_ term: String) -> UInt16? {
        if term.hasPrefix(":"), let port = UInt16(term.dropFirst()) { return port }
        let raw = term.contains("://") ? term : "http://" + term
        guard let url = URLComponents(string: raw), let host = url.host?.lowercased(),
              ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host),
              let port = url.port else { return nil }
        return UInt16(exactly: port)
    }

    static func filtered(_ rows: [Self], by query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return rows }
        if let port = exactPort(term) {
            return rows.filter { $0.port == port }
        }
        return rows.filter {
            String($0.port).contains(term) || String($0.pid).contains(term)
                || $0.name.localizedCaseInsensitiveContains(term) || $0.host.localizedCaseInsensitiveContains(term)
        }
    }
}

enum LocalPorts {
    struct Result: Sendable {
        var rows: [LocalPort]
        var warning: Failure? = nil
        var owners: [Int32: WatchedProcess] = [:]
    }

    enum Failure: String, Error, Sendable {
        case denied = "部分进程受系统保护"
        case timeout = "读取超时，请重试"
        case size = "返回的端口记录过多"
        case unavailable = "无法读取本机端口"
        case malformed = "端口记录格式异常"
        case partial = "部分端口未能读取"
    }

    static func arguments(uid: uid_t) -> [String] {
        ["-nP", "-a", "-u", String(uid), "-iTCP", "-sTCP:LISTEN", "-FpcuftPnT0"]
    }

    static func load() async throws -> Result {
        let work = Task.detached(priority: .utility) { try await read() }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            return result
        } onCancel: { work.cancel() }
    }

    private static func read() async throws -> Result {
        try Task.checkCancellation()
        let uid = getuid()
        guard uid != 0, uid == geteuid() else { throw Failure.denied }
        let started = Date().timeIntervalSince1970 * 1_000_000
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        reader.arguments = arguments(uid: uid)
        reader.environment = ["LC_ALL": "en_US.UTF-8"]
        reader.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        reader.standardOutput = output
        reader.standardError = errors
        let pipes = [output, errors]
        var data = [Data(), Data()]
        for pipe in pipes {
            let fd = pipe.fileHandleForReading.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Failure.unavailable }
        }
        do { try reader.run() } catch { throw Failure.unavailable }
        defer {
            // Cancellation only ever stops our own short-lived lsof child.
            if reader.isRunning { reader.terminate() }
            for pipe in pipes { try? pipe.fileHandleForReading.close() }
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            var eof = true, readBytes = false
            for (index, pipe) in pipes.enumerated() {
                let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count != 0 { eof = false }
                if count > 0 {
                    guard data[index].count + count <= (index == 0 ? 2_097_152 : 65_536) else { throw Failure.size }
                    data[index].append(buffer, count: count)
                    readBytes = true
                } else if count < 0 && errno != EAGAIN && errno != EINTR {
                    throw Failure.unavailable
                }
            }
            if eof && !reader.isRunning { break }
            if !readBytes { try await Task.sleep(for: .milliseconds(30)) }
        }
        guard reader.terminationReason == .exit else { throw Failure.unavailable }
        var result = try parse(data[0], errors: data[1], status: reader.terminationStatus, uid: uid)
        for pid in Set(result.rows.map(\.pid)) {
            if let owner = WatchedProcess.current(pid: pid), Double(owner.started) <= started {
                result.owners[pid] = owner
            }
        }
        for index in result.rows.indices {
            let row = result.rows[index]
            if let owner = result.owners[row.pid], owner.name.count > row.name.count,
               owner.name.hasPrefix(row.name) {
                result.rows[index] = LocalPort(pid: row.pid, name: owner.name, family: row.family,
                                               host: row.host, port: row.port)
            }
        }
        return result
    }

    /// With -F0 each field ends in NUL and each process or file set in NUL + LF.
    /// Reject unknown owners, non-listeners and malformed endpoints independently
    /// of lsof's own selection. Never retain the raw diagnostic or a peer address.
    static func parse(_ output: Data, errors: Data = Data(), status: Int32 = 0, uid: uid_t) throws -> Result {
        let message = String(decoding: errors, as: UTF8.self).lowercased()
        let denied = message.contains("permission denied") || message.contains("operation not permitted")
        let problem: Failure = denied ? .denied : .unavailable
        guard status == 0 || status == 1 else { throw problem }
        if output.isEmpty {
            guard errors.isEmpty else { throw problem }
            // lsof returns 1 with no output for an empty selection.
            return Result(rows: [])
        }
        let text = String(decoding: output, as: UTF8.self)
        let sets = text.components(separatedBy: "\0\n")
        var process: (pid: Int32, name: String)?
        var rows = Set<LocalPort>()
        var warning: Failure? = message.isEmpty && status == 0 ? nil : (denied ? .denied : .partial)
        if sets.last != "" { warning = .malformed }
        for record in sets.dropLast() {
            let fields = record.split(separator: "\0")
            guard let first = fields.first else { process = nil; warning = .malformed; continue }
            func field(_ key: Character) -> String? {
                fields.first { $0.first == key }.map { String($0.dropFirst()) }
            }
            switch first.first {
            case "p":
                process = nil
                guard let pid = Int32(first.dropFirst()), pid > 0, let user = field("u"),
                      let owner = uid_t(user), let name = field("c"), !name.isEmpty,
                      !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                else { warning = .malformed; continue }
                guard owner == uid else { warning = .denied; continue }
                process = (pid, name)
            case "f":
                guard let process else { warning = warning ?? .malformed; continue }
                guard field("P") == "TCP", fields.contains("TST=LISTEN"),
                      let kind = field("t"), let family = LocalPort.Family(rawValue: kind),
                      let name = field("n"), let address = endpoint(name, family: family)
                else { warning = .malformed; continue }
                rows.insert(LocalPort(pid: process.pid, name: process.name, family: family,
                                      host: address.host, port: address.port))
            default:
                process = nil
                warning = .malformed
            }
        }
        if rows.isEmpty { throw warning ?? .malformed }
        let ordered = rows.sorted {
            ($0.port, $0.pid, $0.family.rawValue, $0.host) < ($1.port, $1.pid, $1.family.rawValue, $1.host)
        }
        return Result(rows: ordered, warning: warning)
    }

    private static func endpoint(_ name: String, family: LocalPort.Family) -> (host: String, port: UInt16)? {
        guard let colon = name.lastIndex(of: ":"), !name.contains("->") else { return nil }
        let digits = name[name.index(after: colon)...]
        guard let port = UInt16(digits), port > 0, digits.allSatisfy({ $0.isNumber }) else { return nil }
        var host = String(name[..<colon])
        if host == "*" { return (host, port) }
        switch family {
        case .ipv4:
            var address = in_addr()
            guard inet_pton(AF_INET, host, &address) == 1 else { return nil }
        case .ipv6:
            if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            let parts = host.split(separator: "%", omittingEmptySubsequences: false)
            guard parts.count == 1 || (parts.count == 2 && !parts[1].isEmpty &&
                    parts[1].allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) })) else { return nil }
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(parts[0]), &address) == 1 else { return nil }
        }
        return (host, port)
    }
}
