import Darwin
import Foundation

/// Runs the bundled preview in a private directory and a separate process group.
/// The only input to the app is the raw NUL-delimited ledger from a successful run.
struct MoleRunner: Sendable {
    enum Failure: LocalizedError {
        case unavailable, workspace, launch, timedOut, interrupted, exited(Int32), missing, tooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable: "找不到 Mole 或系统隔离工具。"
            case .workspace: "无法创建扫描临时目录。"
            case .launch: "无法启动 Mole 扫描。"
            case .timedOut: "Mole 扫描超时，请稍后重试。"
            case .interrupted: "Mole 扫描意外中断。"
            case .exited(let code): "Mole 扫描未完成，错误码 \(code)。"
            case .missing: "没有收到完整的扫描清单。"
            case .tooLarge: "扫描清单超过 32 MB，未载入结果。"
            }
        }
    }

    private let resources: URL
    private let home: URL
    private let tempRoot: URL
    private let timeout: Duration

    init() {
        self.init(
            resources: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Mole"),
            home: FileManager.default.homeDirectoryForCurrentUser,
            tempRoot: FileManager.default.temporaryDirectory, timeout: .seconds(180))
    }

    init(resources: URL, home: URL, tempRoot: URL, timeout: Duration) {
        self.resources = resources
        self.home = home
        self.tempRoot = tempRoot
        self.timeout = timeout
    }

    struct Preview: Sendable {
        let ledger: Data
        var deferred: String? = nil
    }

    func preview(progress: @escaping @Sendable (String) -> Void) async throws -> Preview {
        try Task.checkCancellation()
        // A sandbox path must be physical. Foundation may simplify /private/var to /var.
        guard let physical = realpath(tempRoot.path, nil) else { throw Failure.workspace }
        defer { free(physical) }
        var template = (String(cString: physical) + "/UndulaMole.XXXXXXXX").utf8CString
        guard let work = template.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }) else { throw Failure.workspace }
        defer { try? FileManager.default.removeItem(atPath: work) }
        let pid = try launch(in: work)
        let output = FileHandle(forReadingAtPath: work + "/out")
        defer { try? output?.close() }
        var sections = Sections()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var status: Int32 = 0
        while true {
            let child = waitpid(pid, &status, WNOHANG)
            if child < 0 {
                if errno == EINTR { continue }
                throw Failure.interrupted
            }
            if let output { sections.read(output, progress: progress) }
            if child == pid { break }
            do {
                try Task.checkCancellation()
                guard clock.now < deadline else { throw Failure.timedOut }
                try await Task.sleep(for: .milliseconds(125))
            } catch {
                // The group leader is our unreaped child. Its ID cannot have been
                // recycled, and POSIX_SPAWN_SETPGROUP separated it from the app.
                kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                throw error
            }
        }
        try Task.checkCancellation()
        guard status & 0x7f == 0 else { throw Failure.interrupted }
        guard status == 0 else { throw Failure.exited((status >> 8) & 0xff) }
        return Preview(ledger: try ledger(at: work + "/items"), deferred: sections.deferred)
    }

    private func launch(in work: String) throws -> pid_t {
        let sandbox = "/usr/bin/sandbox-exec"
        let profile = resources.appendingPathComponent("preview.sb").path
        let script = resources.appendingPathComponent("preview.sh").path
        guard access(sandbox, X_OK) == 0, access(profile, R_OK) == 0, access(script, R_OK) == 0 else {
            throw Failure.unavailable
        }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.launch }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.launch }
        defer { posix_spawnattr_destroy(&attributes) }

        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_addchdir(&actions, work) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, work + "/out", O_WRONLY | O_CREAT | O_EXCL, 0o600) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { throw Failure.launch }

        let args = [sandbox, "-D", "WORK=" + work, "-D", "USER_HOME=" + home.path, "-f", profile,
                    "/bin/bash", "--noprofile", "--norc", script]
        let environment = ["HOME=" + home.path, "USER=" + NSUserName(), "TMPDIR=" + work,
                           "PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        var argv = args.map { strdup($0) } + [nil]
        var envp = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        guard !argv.dropLast().contains(nil), !envp.dropLast().contains(nil),
              posix_spawn(&pid, sandbox, &actions, &attributes, &argv, &envp) == 0, pid > 1
        else { throw Failure.launch }
        return pid
    }

    private func ledger(at path: String) throws -> Data {
        let limit = 32 * 1024 * 1024
        let fd = open(path, O_NOFOLLOW | O_NONBLOCK | O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.missing }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else { throw Failure.missing }
        guard info.st_size <= limit else { throw Failure.tooLarge }
        do {
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count == info.st_size else { throw Failure.missing }
            return data
        } catch { throw Failure.missing }
    }

    // Do not expose filenames from the CLI. Only surface section labels and the deferred app summary.
    private struct Sections {
        private static let names = [
            "User essentials": "用户缓存和日志", "App caches": "应用缓存", "Browsers": "浏览器缓存",
            "Developer tools": "开发工具", "Apps & utilities": "应用数据", "Virtualization": "虚拟机缓存",
            "Application Support": "应用日志", "Apple Silicon updates": "更新缓存",
        ]
        private var pending = Data()
        private(set) var deferred: String?

        mutating func read(_ output: FileHandle, progress: (String) -> Void) {
            guard let chunk = try? output.read(upToCount: 65536) else { return }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<end], as: UTF8.self)
                pending.removeSubrange(...end)
                let skipped = "Skipped in this preview · "
                if line.hasPrefix(skipped), line.count <= 360 {
                    deferred = String(line.dropFirst(skipped.count))
                }
                if line.hasPrefix("➤ "), let name = Self.names[String(line.dropFirst(2))] {
                    progress("正在扫描" + name)
                }
            }
            if pending.count > 1024 { pending.removeAll() }
        }
    }
}
