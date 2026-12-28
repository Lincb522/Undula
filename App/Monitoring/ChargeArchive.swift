import Darwin
import Foundation

/// Explicit, read-only backfill. The endpoints are observed battery levels, not
/// measured charging time, adapter power, or energy delivered to the battery.
enum ChargeArchive {
    struct Entry: Identifiable, Codable, Sendable, Equatable {
        let start: Date
        let end: Date
        let startPercent: Int
        let endPercent: Int
        var id: Date { start }
    }

    enum Failure: LocalizedError {
        case unavailable, timedOut, tooLarge
        var errorDescription: String? {
            switch self {
            case .unavailable: "无法读取系统电源日志。"
            case .timedOut: "读取电源日志超时，请稍后重试。"
            case .tooLarge: "电源日志过大，已停止读取。"
            }
        }
    }

    static func load() async throws -> [Entry] {
        let work = Task.detached(priority: .utility) {
            let text = try await readLog()
            try Task.checkCancellation()
            return parse(text)
        }
        return try await withTaskCancellationHandler {
            let entries = try await work.value
            try Task.checkCancellation()
            return entries
        } onCancel: { work.cancel() }
    }

    private static func readLog() async throws -> String {
        try Task.checkCancellation()
        let prefixes = ["handleChargingStateUpdate State:", "Power Source change. Source:",
                        "Battery percentage last ", "Entering Sleep", "Wake from", "DarkWake"]
        let filter = prefixes.map { "eventMessage BEGINSWITH \"\($0)\"" }.joined(separator: " OR ")
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        reader.arguments = ["show", "--style", "compact", "--timezone", "UTC", "--last", "48h",
                            "--predicate", "subsystem == \"com.apple.powerd\" AND (\(filter))"]
        reader.standardInput = FileHandle.nullDevice
        reader.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        reader.standardOutput = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Failure.unavailable }
        do { try reader.run() } catch { throw Failure.unavailable }
        defer {
            if reader.isRunning { reader.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 2_097_152 else { throw Failure.tooLarge }
                data.append(buffer, count: count)
                continue
            }
            if count == 0, !reader.isRunning { break }
            guard count >= 0 || errno == EAGAIN || errno == EINTR else { throw Failure.unavailable }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard reader.terminationReason == .exit, reader.terminationStatus == 0 else { throw Failure.unavailable }
        return String(decoding: data, as: UTF8.self)
    }

    private struct Span {
        let pid: Substring
        let start: Date
        let initial: Int
        var last: Date
        var level: Int
        var priorPeriodic: Int?
    }

    static func parse(_ text: String) -> [Entry] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        var span: Span?
        var result: [Entry] = []
        var ids = Set<Date>()
        func finish() {
            defer { span = nil }
            guard let current = span, current.last > current.start, current.level > current.initial,
                  ids.insert(current.start).inserted else { return }
            result.append(Entry(start: current.start, end: current.last,
                                startPercent: current.initial, endPercent: current.level))
        }

        // Older boots may appear in a separate log block. Never carry state across
        // a clock reversal, powerd restart, sleep, or missed five-minute samples.
        for line in text.split(separator: "\n") {
            guard !Task.isCancelled else { return [] }
            guard let process = line.range(of: " powerd["), let colon = line[process.upperBound...].firstIndex(of: ":"),
                  let marker = line.range(of: "] [com.apple.powerd:"), let suffix = line[marker.upperBound...].range(of: "] "),
                  let time = formatter.date(from: String(line.prefix(23))) else { span = nil; continue }
            let pid = line[process.upperBound..<colon]
            let message = line[suffix.upperBound...]
            if let current = span, current.pid != pid || !(0...390).contains(time.timeIntervalSince(current.last)) {
                span = nil
            }

            if message.hasPrefix("handleChargingStateUpdate State:") {
                let fields = message.split(separator: " ")
                guard let raw = fields.first(where: { $0.hasPrefix("UISOC:") }),
                      let level = Int(raw.dropFirst(6)), (0...100).contains(level) else { span = nil; continue }
                let charging = message.hasPrefix("handleChargingStateUpdate State:Charging VBUS:1 ")
                if var current = span {
                    if level < current.level { span = nil }
                    else {
                        current.level = level
                        current.last = time
                        span = current
                    }
                }
                if !charging { finish() }
                else if span == nil { span = Span(pid: pid, start: time, initial: level, last: time, level: level) }
            } else if message.hasPrefix("Battery percentage last ") {
                let fields = message.split(separator: " ")
                guard var current = span, fields.count == 6, fields[4] == "now",
                      let previous = Int(fields[3]), (0...100).contains(previous),
                      current.priorPeriodic == nil || current.priorPeriodic == previous,
                      let level = Int(fields[5]), (current.level...100).contains(level)
                else { span = nil; continue }
                // The first periodic reading may refer back to a sample from before AC was connected.
                current.last = time
                current.level = level
                current.priorPeriodic = level
                span = current
            } else if message.hasPrefix("Power Source change. Source:") || message.hasPrefix("Entering Sleep")
                        || message.hasPrefix("Wake from") || message.hasPrefix("DarkWake") {
                // Source changes and sleep close at the last recorded level. No extrapolation.
                finish()
            } else {
                span = nil
            }
        }
        // A still-active last span belongs to live tracking.
        return result.sorted { $0.start > $1.start }
    }
}
