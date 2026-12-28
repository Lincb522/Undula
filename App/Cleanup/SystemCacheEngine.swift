import CoreServices
import Darwin
import Foundation
import Security

/// A distinct action from VM_PURGABLE_PURGE_ALL. The OS disk buffer cache is
/// memory-backed. The command cannot tell us an attributable byte count.
enum SystemCacheResult: Equatable, Sendable {
    case completed, cancelled, unavailable, failed(Int32?)
    case denied(Int32), runnerFailed(Int32?), timedOut

    var title: String {
        switch self {
        case .completed: "文件缓存刷新已完成"
        case .cancelled: "已取消系统授权"
        case .unavailable: "系统缓存工具不可用"
        case .denied: "未获得管理员授权"
        case .runnerFailed: "系统授权工具出错"
        case .timedOut: "等待超时，结果未确认"
        case .failed: "未能确认文件缓存刷新"
        }
    }

    var explanation: String {
        switch self {
        case .completed: "macOS 已刷新文件缓存。再次读取文件时，缓存会重新建立。系统没有报告释放量。"
        case .cancelled: "已取消本次授权。"
        case .unavailable: "这台 Mac 上的系统缓存工具不可用。"
        case .denied: "macOS 未允许这次操作。请在当前 Mac 上用管理员账户授权。"
        case .runnerFailed: "系统授权工具没有正常完成，无法确认文件缓存是否已刷新。"
        case .timedOut: "等待系统回复超时。操作可能仍在进行，请先检查授权窗口，暂时不要重复操作。"
        case .failed(let code): code == nil
            ? "没有收到完整的系统回复，无法确认文件缓存是否已刷新。"
            : "系统缓存工具返回错误。可在技术详情中查看错误码。"
        }
    }

    var errorDetail: String? {
        switch self {
        case .denied(let code): "授权错误 \(code)"
        case .runnerFailed(let code?): "授权工具返回 \(code)"
        case .failed(let code?): "系统返回 \(code)"
        default: nil
        }
    }

    static func parse(_ text: String, exited: Bool) -> Self {
        guard exited else { return .failed(nil) }
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if reply == "completed" { return .completed }
        guard let code = Int32(reply) else { return .failed(nil) }
        switch code {
        case Int32(userCanceledErr), errAuthorizationCanceled: return .cancelled
        case errAuthorizationDenied, errAuthorizationInteractionNotAllowed,
             Int32(errAEPrivilegeError), Int32(errAEEventNotPermitted):
            return .denied(code)
        case Int32(errAETimeout): return .timedOut
        case ..<0: return .runnerFailed(code)
        default: return .failed(code)
        }
    }
}

enum SystemCacheEngine {
    // A fixed Standard Additions call, no file names, path choices, or arguments from
    // the UI. The system owns authentication. Never collect or store credentials.
    static let source = """
        try
            do shell script "/usr/sbin/purge" with administrator privileges with prompt "Undula 请求刷新内存中的系统文件缓存。不会删除文件或退出应用。"
            return "completed"
        on error errorText number errorNumber
            return errorNumber as string
        end try
        """
    static var available: Bool {
        ["/usr/sbin/purge", "/usr/bin/osascript"].allSatisfy { path in
            var st = stat()
            return lstat(path, &st) == 0 && st.st_uid == 0 && st.st_mode & S_IFMT == S_IFREG
                && st.st_mode & 0o022 == 0 && access(path, X_OK) == 0
        }
    }

    static func refresh() async -> SystemCacheResult {
        guard !Task.isCancelled else { return .cancelled }
        guard available else { return .unavailable }
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        worker.arguments = ["-e", source]
        worker.currentDirectoryURL = URL(fileURLWithPath: "/")
        worker.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        worker.standardInput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        let result = Pipe()
        worker.standardOutput = result
        do { try worker.run() }
        catch { return .runnerFailed(Int32(exactly: (error as NSError).code)) }

        return await waitForReply(
            timeout: .seconds(120), running: { worker.isRunning },
            stop: { if worker.isRunning { worker.terminate() } }
        ) {
            guard worker.terminationReason == .exit else { return .runnerFailed(nil) }
            guard worker.terminationStatus == 0 else { return .runnerFailed(worker.terminationStatus) }
            return readReply(from: result.fileHandleForReading)
        }
    }

    // Only signal our own unprivileged osascript child. It may already have passed
    // the request to the system, so neither timeout nor interruption implies success.
    static func waitForReply(
        timeout: Duration, running: () -> Bool, stop: () -> Void, collect: () -> SystemCacheResult
    ) async -> SystemCacheResult {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while running() {
            let now = clock.now
            guard now < deadline else {
                stop()
                return .timedOut
            }
            do { try await clock.sleep(until: min(deadline, now.advanced(by: .milliseconds(125)))) }
            catch {
                stop()
                return .failed(nil)
            }
        }
        return collect()
    }

    // The fixed script returns just one short status token. Don't wait for EOF:
    // a descendant can inherit the write end even after osascript has exited.
    static func readReply(from handle: FileHandle) -> SystemCacheResult {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return .failed(nil) }
        var bytes = [UInt8](repeating: 0, count: 65)
        let count = Darwin.read(fd, &bytes, bytes.count)
        guard (1...64).contains(count) else { return .failed(nil) }
        return .parse(String(decoding: bytes.prefix(count), as: UTF8.self), exited: true)
    }
}
