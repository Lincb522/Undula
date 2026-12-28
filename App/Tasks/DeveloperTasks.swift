import Darwin
import Foundation

struct DeveloperTool: Sendable {
    let kind: String
    let isService: Bool
    var project: String?
    var scheme: String?
    var module: String?
    var buildDirectory: URL?

    init(_ kind: String, service: Bool = false) {
        self.kind = kind
        isService = service
    }

    func matches(_ term: String) -> Bool {
        [kind, project, scheme, module].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    static func identify(name: String, id: RunningID) -> Self? {
        switch name.lowercased() {
        case "xcode": return Self("开发环境", service: true)
        case "xcbuildservice", "xcbbuildservice", "swbbuildservice", "swiftbuildservice", "swift-build-service",
            "xcbuild":
            return Self("构建服务", service: true)
        case "sourcekitservice", "sourcekit-lsp", "sourcekitd", "swift-plugin-server":
            return Self("代码服务", service: true)
        case "xctestmanagerd", "testmanagerd", "xctestbootstrap": return Self("测试服务", service: true)
        case "com.apple.coresimulator.coresim", "com.apple.coresimulator.coresimulatorservice",
            "simulator", "simulatortrampoline", "simlaunchhost.arm64", "simdiskimaged":
            return Self("模拟器", service: true)
        case "debugserver", "lldb-rpc-server": return Self("调试服务", service: true)
        case "xcodebuild", "swift-frontend", "swiftc", "swift-build", "swift-test", "xctest",
            "clang", "clang++", "ld", "ld-classic", "actool", "ibtool", "metal", "metallib",
            "swift-driver", "swift-autolink-extract", "swift-emit-module", "swift-package":
            break
        default: return nil
        }

        // Avoid false positives from applications with a short tool name like "ld".
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(id.pid, &path, UInt32(path.count)) > 0 else { return nil }
        let executable = String(cString: path)
        guard
            executable.contains("/Contents/Developer/") || executable.contains("/CommandLineTools/")
                || executable.contains(".xctoolchain/") || executable.hasPrefix("/usr/bin/")
                || executable.contains("/Xcode/Agents/")
        else { return nil }
        let tool = name.lowercased()
        switch tool {
        case "ld", "ld-classic", "swift-autolink-extract": return Self("链接")
        case "actool", "ibtool": return Self("资源编译")
        case "metal", "metallib": return Self("着色器编译")
        case "swift-build": return Self("包构建")
        case "swift-test": return Self("包测试")
        case "swift-package": return Self("依赖解析")
        default: break
        }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(id.pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, id.matches(bsd),
            bsd.pbi_uid == getuid(), bsd.pbi_ruid == getuid()
        else { return nil }
        return readToolArguments(tool, pid: id.pid)
    }

    // Inspect only known tools owned by this user. Stop at argc, never decode the
    // environment, and retain only build metadata and the derived data directory.
    private static func readToolArguments(_ tool: String, pid: pid_t) -> Self {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = min(max(65536, sysconf(_SC_ARG_MAX)), 2 * 1024 * 1024)
        var buffer = [UInt8](repeating: 0, count: size)
        let rc = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        let fallback = parse(tool, arguments: [])
        guard rc == 0, size > 4, size <= buffer.count else { return fallback }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, let end = buffer[4..<size].firstIndex(of: 0) else { return fallback }
        var start = end + 1
        while start < size && buffer[start] == 0 { start += 1 }
        var args: [String] = []
        for i in 0..<min(argc, 512) {
            guard start < size, let next = buffer[start..<size].firstIndex(of: 0) else { break }
            if i > 0 {
                args.append(next - start <= 4096 ? String(decoding: buffer[start..<next], as: UTF8.self) : "")
            }
            start = next + 1
        }
        let cwd = tool == "xcodebuild" && args.contains("-derivedDataPath") ? BuildDiscovery.workingDirectory(pid) : nil
        return parse(tool, arguments: args, cwd: cwd)
    }

    static func parse(_ tool: String, arguments: [String], cwd: URL? = nil) -> Self {
        let kind: String
        switch tool {
        case "xcodebuild":
            if !Set(arguments)
                .isDisjoint(with: ["-version", "-list", "-showBuildSettings", "-showsdks", "-showdestinations"])
            {
                kind = "工程查询"
            } else if arguments.contains("-resolvePackageDependencies") {
                kind = "依赖解析"
            } else if arguments.contains("test") || arguments.contains("test-without-building") {
                kind = "测试"
            } else if arguments.contains("build-for-testing") {
                kind = "测试构建"
            } else if arguments.contains("archive") {
                kind = "归档"
            } else if arguments.contains("-exportArchive") {
                kind = "导出"
            } else if arguments.contains("clean") && !arguments.contains("build") {
                kind = "清理"
            } else {
                kind = "构建"
            }
        case "xctest": kind = "测试"
        case "clang", "clang++": kind = "Clang 编译"
        default: kind = "Swift 编译"
        }
        var result = Self(kind)
        result.buildDirectory = BuildDiscovery.location(tool: tool, arguments: arguments, cwd: cwd)
        for (key, value) in zip(arguments, arguments.dropFirst()) {
            guard !value.isEmpty, !value.hasPrefix("-"), !value.contains("="), !value.contains("://"),
                value.rangeOfCharacter(from: .controlCharacters) == nil
            else { continue }
            switch key {
            case "-project", "-workspace":
                let file = URL(fileURLWithPath: value)
                guard ["xcodeproj", "xcworkspace"].contains(file.pathExtension) else { continue }
                result.project = file.deletingPathExtension().lastPathComponent
            case "-scheme", "-module-name":
                guard !value.contains("/"), value.count <= 128 else { continue }
                if key == "-scheme" { result.scheme = value } else { result.module = value }
            default: break
            }
        }
        return result
    }
}

struct BuildRecord: Identifiable, Sendable {
    let id: URL
    let project: String
    let scheme: String
    let testing: Bool
    let date: Date
    let duration: TimeInterval?
    let warnings: Int?
    let errors: Int?
    let failures: Int?
    let status: String
    var action = "构建"
    var configuration = ""
    var workspace: URL? = nil
    var kind: String { testing ? "测试" : action }

    var timeRange: ClosedRange<Date>? {
        guard let duration, duration.isFinite, duration > 0, date.timeIntervalSinceReferenceDate.isFinite else {
            return nil
        }
        let end = date.addingTimeInterval(duration)
        guard end.timeIntervalSinceReferenceDate.isFinite, end > date else { return nil }
        return date...end
    }
    var title: String { !scheme.isEmpty ? scheme : project }

    func matches(_ term: String) -> Bool {
        term.isEmpty
            || [project, scheme, kind, status, configuration].contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

actor BuildHistory {
    var indexEntries: [BuildFolder] = []
    var indexDate: ContinuousClock.Instant?

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Developer/Xcode/DerivedData")
    }

    struct Output: Sendable {
        let records: [BuildRecord]
        let notice: String?
        var sources: [BuildFolder] = []
    }

    // Xcode's log-store manifest is optional and its schema may change. Restrict
    // discovery to one level under DerivedData and avoid reading any log bodies.
    func read(from root: URL, direct: Bool = false) -> Output {
        let manager = FileManager.default
        let empty = Output(records: [], notice: "未找到构建或测试记录。可以选择自定义 DerivedData 目录。")
        var attributes = stat()
        guard stat(root.path, &attributes) == 0 else {
            let missing = errno == ENOENT || errno == ENOTDIR
            let message = missing ? "构建目录不存在。请检查磁盘连接或重新选择目录。" : "无法访问构建目录，请检查权限或重新选择目录。"
            return Output(records: [], notice: message)
        }
        guard attributes.st_mode & S_IFMT == S_IFDIR else {
            return Output(records: [], notice: "该路径不是文件夹，请重新选择构建目录。")
        }
        var roots = [root]
        if !direct && !manager.fileExists(atPath: root.appendingPathComponent("Logs").path) {
            guard
                let children = try? manager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
            else {
                return Output(records: [], notice: "无权读取目录，请重新选择。")
            }
            roots = children.filter {
                let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return v?.isDirectory == true && v?.isSymbolicLink == false
            }
        }

        var results: [BuildRecord] = []
        var skipped = false
        for base in roots {
            lazy var workspace = BuildDiscovery.workspace(in: base)
            for kind in ["Build", "Test"] {
                guard !Task.isCancelled else { return empty }
                let dir = base.appendingPathComponent("Logs/\(kind)")
                let file = dir.appendingPathComponent("LogStoreManifest.plist")
                guard manager.fileExists(atPath: file.path) else { continue }
                guard file.resolvingSymlinksInPath().path.hasPrefix(base.resolvingSymlinksInPath().path + "/"),
                    let props = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                    props.isRegularFile == true, let size = props.fileSize, size <= 16 * 1024 * 1024,
                    let data = try? Data(contentsOf: file),
                    let items = try? PropertyListSerialization.propertyList(from: data, format: nil)
                        as? [String: Any],
                    let logs = items["logs"] as? [String: [String: Any]]
                else {
                    skipped = true
                    continue
                }
                // Parent scans and direct Spotlight results may use /var and
                // /private/var aliases for the same log store.
                let canonical = dir.resolvingSymlinksInPath().standardizedFileURL
                for record in logs.values {
                    guard var row = Self.parse(record, directory: canonical, testing: kind == "Test") else {
                        skipped = true
                        continue
                    }
                    row.workspace = workspace
                    results.append(row)
                }
            }
        }
        if results.isEmpty && !skipped { return empty }
        let ordered = results.sorted { $0.date > $1.date }
        var ids = Set<URL>()
        return Output(
            records: Array(ordered.filter { ids.insert($0.id).inserted }.prefix(200)),
            notice: skipped ? "部分记录不可读或格式不受支持" : nil)
    }

    static func parse(_ record: [String: Any], directory: URL, testing: Bool) -> BuildRecord? {
        guard let name = record["fileName"] as? String, !name.contains("/"),
            name.hasSuffix(".xcactivitylog") || name.hasSuffix(".xcresult"),
            let start = record["timeStartedRecording"] as? Double, start.isFinite, start > 0,
            start < 1e11
        else { return nil }
        let end = record["timeStoppedRecording"] as? Double
        let duration = end.flatMap { $0 > start && $0 < 1e11 ? $0 - start : nil }
        let project = record["schemeIdentifier-containerName"] as? String
        let scheme = record["schemeIdentifier-schemeName"] as? String ?? ""
        let metrics = record["primaryObservable"] as? [String: Any] ?? [:]
        func reportedCount(_ field: String) -> Int? {
            guard let value = metrics[field] as? Int, value >= 0 else { return nil }
            return value
        }
        let errors = reportedCount("totalNumberOfErrors")
        let warnings = reportedCount("totalNumberOfWarnings")
        let failures = reportedCount("totalNumberOfTestFailures")
        let hasFailures = (errors ?? 0) > 0 || (failures ?? 0) > 0
        let status: String
        switch metrics["highLevelStatus"] as? String {
        case "E", "F": status = "失败"
        case "C": status = "已取消"
        case "S": status = hasFailures ? "失败" : "成功"
        default: status = hasFailures ? "失败" : "未知"
        }
        // Xcode also places logs from test builds in Logs/Build. Keep just the
        // action and optional configuration, without storing the whole signature.
        let signature = record["signature"] as? String ?? record["title"] as? String ?? ""
        let action: String
        switch signature.split(separator: " ", maxSplits: 1).first {
        case "Building": action = "构建"
        case "Testing": action = "测试构建"
        case "Archiving": action = "归档"
        case "Analyzing": action = "分析"
        case "Cleaning": action = "清理"
        case nil: action = "构建"
        default: action = "其他构建"
        }
        var configuration = ""
        if let marker = signature.range(of: " and configuration ", options: .backwards) {
            let suffix = signature[marker.upperBound...]
            if suffix.count <= 80, !suffix.contains("/"), suffix.rangeOfCharacter(from: .controlCharacters) == nil {
                configuration = String(suffix)
            }
        }
        return BuildRecord(
            id: directory.appendingPathComponent(name),
            project: project.map { ($0 as NSString).lastPathComponent } ?? "未标注工程",
            scheme: scheme, testing: testing, date: Date(timeIntervalSinceReferenceDate: start),
            duration: duration, warnings: warnings, errors: errors, failures: failures, status: status,
            action: action, configuration: configuration)
    }
}
