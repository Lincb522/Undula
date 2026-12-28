import CoreServices
import Darwin
import Foundation

/// History sources are read-only. Never share these locations with disk cleanup.
struct BuildFolder: Identifiable, Equatable, Sendable {
    enum Origin: String, Sendable {
        case active = "当前构建"
        case xcode = "Xcode 设置"
        case environment = "构建环境"
        case standard = "默认目录"
        case spotlight = "Spotlight"
        case chosen = "手动选择"
    }
    let url: URL
    let origin: Origin
    var id: String { url.path }
    var shortPath: String { (url.path as NSString).abbreviatingWithTildeInPath }
    var directOnly: Bool { origin == .active || origin == .spotlight }
}

struct BuildDiscovery {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
    }

    /// A Spotlight query can silently exclude Documents. Only after an explicit
    /// user action, open the directory for reading so macOS can ask for access.
    /// Do not enumerate personal files, persist a grant, or change the history root.
    static func requestDocuments(_ url: URL = documents) -> Bool {
        guard url.isFileURL, let directory = opendir(url.path) else { return false }
        closedir(directory)
        return true
    }

    static func path(_ value: String, relativeTo cwd: URL? = nil) -> URL? {
        guard !value.isEmpty, value.utf8.count < 4096, !value.contains("://"),
              !value.hasPrefix("-"), !value.contains("$("), !value.contains("$" + "{"),
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let path = value.hasPrefix("~/") ? (value as NSString).expandingTildeInPath : value
        guard path.hasPrefix("/") || (cwd != nil && !path.hasPrefix("~")) else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true, relativeTo: cwd).absoluteURL.standardizedFileURL
        return folder.path == "/" ? nil : folder
    }

    /// DerivedData records the source workspace separately from individual log entries.
    /// Read only the small local metadata file, never follow a project reference during discovery.
    static func workspace(in base: URL) -> URL? {
        let file = base.appendingPathComponent("info.plist")
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, (1...1_048_576).contains(st.st_size),
              let data = try? handle.read(upToCount: Int(st.st_size)), data.count == st.st_size,
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let raw = info["WorkspacePath"] as? String, raw.hasPrefix("/"), !raw.hasPrefix("//"),
              !raw.contains("/../"), let url = path(raw), ["xcodeproj", "xcworkspace"].contains(url.pathExtension)
        else { return nil }
        let parent = url.deletingLastPathComponent()
        if url.lastPathComponent == "project.xcworkspace", parent.pathExtension == "xcodeproj" { return parent }
        return url
    }

    static func workingDirectory(_ pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let directory = withUnsafeBytes(of: info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path(directory)
    }

    static func location(tool: String, arguments: [String], cwd: URL?) -> URL? {
        if tool == "xcodebuild", let index = arguments.lastIndex(of: "-derivedDataPath"),
           index + 1 < arguments.count {
            return path(arguments[index + 1], relativeTo: cwd)
        }
        // In Xcode GUI builds there is no xcodebuild parent. Use the conventional
        // output suffixes passed to the active compiler, never its source file paths.
        guard ["swift-frontend", "swiftc", "clang", "clang++", "swift-driver"].contains(tool) else { return nil }
        // The module cache can be shared by every project in DerivedData.
        // Prefer the project's own index store regardless of argument order.
        var moduleRoot: URL?
        for (key, value) in zip(arguments, arguments.dropFirst()) where key == "-module-cache-path" || key == "-index-store-path" {
            guard let folder = path(value) else { continue }
            if key == "-module-cache-path", folder.lastPathComponent == "ModuleCache.noindex" {
                moduleRoot = folder.deletingLastPathComponent()
            }
            if key == "-index-store-path", folder.path.hasSuffix("/Index.noindex/DataStore") {
                return folder.deletingLastPathComponent().deletingLastPathComponent()
            }
        }
        return moduleRoot
    }

    static func configured() -> [BuildFolder] {
        let domain = "com.apple.dt.Xcode" as CFString
        let keys = ["IDECustomDerivedDataLocation", "DerivedDataCustomLocation"]
        var folders: [BuildFolder] = []
        for key in keys {
            if let raw = CFPreferencesCopyAppValue(key as CFString, domain) as? String, let url = path(raw) {
                folders.append(BuildFolder(url: url, origin: .xcode))
            }
        }
        let environment = ProcessInfo.processInfo.environment
        for key in ["DERIVED_DATA_DIR", "DERIVED_DATA_PATH", "XCODE_DERIVED_DATA_PATH", "XCODE_DERIVED_DATA_DIR"] {
            if let raw = environment[key], let url = path(raw) {
                folders.append(BuildFolder(url: url, origin: .environment))
            }
        }
        return folders
    }

    static func indexedDirectory(for file: URL, under home: URL) -> URL? {
        guard file.isFileURL, file.lastPathComponent == "LogStoreManifest.plist" else { return nil }
        let folder = file.deletingLastPathComponent()
        let logs = folder.deletingLastPathComponent()
        guard ["Test", "Build"].contains(folder.lastPathComponent), logs.lastPathComponent == "Logs" else { return nil }
        let base = logs.deletingLastPathComponent().standardizedFileURL
        let local = home.standardizedFileURL
        guard base.path.hasPrefix(local.path + "/"),
              !base.pathComponents.contains(where: { $0.hasPrefix(".") }),
              !base.path.hasPrefix(local.appendingPathComponent("Library/Mobile Documents").path + "/"),
              !base.path.hasPrefix(local.appendingPathComponent("Library/CloudStorage").path + "/")
        else { return nil }
        return base
    }

    /// Query only existing index entries, never walk the user's home directory.
    /// This is run on the history actor, not the main thread.
    static func indexed() -> [BuildFolder] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let predicate = "kMDItemFSName == 'LogStoreManifest.plist'" as CFString
        guard let query = MDQueryCreate(kCFAllocatorDefault, predicate, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [home.path] as CFArray, 0)
        MDQuerySetMaxCount(query, 512)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        defer { MDQueryStop(query) }
        var matches: [URL: Date] = [:]
        for index in 0..<MDQueryGetResultCount(query) {
            guard !Task.isCancelled, let pointer = MDQueryGetResultAtIndex(query, index) else { break }
            let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  let base = indexedDirectory(for: URL(fileURLWithPath: path), under: home),
                  base.resolvingSymlinksInPath().path == base.path else { continue }
            let modified = MDItemCopyAttribute(item, kMDItemFSContentChangeDate) as? Date ?? .distantPast
            matches[base] = max(matches[base] ?? .distantPast, modified)
        }
        return matches.sorted { $0.value > $1.value }.prefix(64).map { BuildFolder(url: $0.key, origin: .spotlight) }
    }
}

extension BuildHistory {
    func discover(active: [URL], refresh: Bool = false) -> [BuildFolder] {
        if refresh || indexDate.map({ ContinuousClock.now - $0 > .seconds(90) }) != false {
            indexEntries = BuildDiscovery.indexed()
            if !Task.isCancelled { indexDate = .now }
        }
        let candidates = active.prefix(24).map { BuildFolder(url: $0, origin: .active) }
            + BuildDiscovery.configured()
            + [BuildFolder(url: Self.defaultDirectory, origin: .standard)]
            + indexEntries
        return Self.distinct(candidates)
    }

    static func distinct(_ candidates: [BuildFolder]) -> [BuildFolder] {
        var positions = [String: Int]()
        var result = [BuildFolder]()
        for folder in candidates {
            let url = folder.url.standardizedFileURL
            guard url.path != "/" else { continue }
            let candidate = BuildFolder(url: url, origin: folder.origin)
            if let index = positions[url.path] {
                // A compiler's shared module cache must not mask a configured
                // DerivedData root that can contain individual project folders.
                if result[index].directOnly && !candidate.directOnly { result[index] = candidate }
            } else {
                positions[url.path] = result.count
                result.append(candidate)
            }
        }
        return result
    }

    func aggregate(_ candidates: [BuildFolder]) -> Output {
        var records = [BuildRecord]()
        var sources = [BuildFolder]()
        var incomplete = false
        var seen = Set<String>()
        for folder in Self.distinct(candidates) {
            guard !Task.isCancelled else { break }
            // A command-line location or an index match points directly at a
            // build. Never enumerate another directory based on process args.
            let direct = folder.directOnly
            if direct && !FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Logs").path) {
                continue
            }
            let output = read(from: folder.url, direct: direct)
            let fresh = output.records.filter { seen.insert($0.id.standardizedFileURL.path).inserted }
            if !fresh.isEmpty {
                sources.append(folder)
                records.append(contentsOf: fresh)
                if output.notice != nil { incomplete = true }
            } else if folder.origin == .xcode || folder.origin == .environment {
                incomplete = incomplete || output.notice?.contains("访问") == true || output.notice?.contains("无权") == true
            }
        }
        records.sort { $0.date == $1.date ? $0.id.path < $1.id.path : $0.date > $1.date }
        let notice = records.isEmpty
            ? (incomplete ? "无法读取 Xcode 构建目录。请在下方选择目录。" : "没有找到构建或测试记录。可在下方选择 DerivedData。")
            : (incomplete ? "部分记录未能读取" : nil)
        return Output(records: Array(records.prefix(200)), notice: notice, sources: sources)
    }
}
