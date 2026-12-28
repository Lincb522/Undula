import AppKit
import Darwin
import Foundation

enum CleanKind: String, CaseIterable, Identifiable, Sendable {
    case logs = "旧日志"
    case caches = "应用缓存"
    case builds = "Xcode 构建产物"
    var id: String { rawValue }
    var folder: String {
        switch self {
        case .logs: return "Logs"
        case .caches: return "Caches"
        case .builds: return "Developer/Xcode/DerivedData"
        }
    }
    var symbol: String {
        switch self {
        case .logs: return "doc.text"
        case .caches: return "externaldrive"
        case .builds: return "hammer"
        }
    }
    func allowed(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
        let name = parts.last!.lowercased()
        switch self {
        case .logs:
            return [".log", ".log.gz", ".ips", ".crash", ".spin", ".diag", ".tracev3"]
                .contains(where: name.hasSuffix)
        case .caches:
            if parts.starts(with: ["Google", "Chrome"]) || parts.first == "com.apple.python" {
                return RecognizedCache.matches(parts)
            }
            // Restrict to recognizable, reproducible cache data, never databases or preferences.
            return parts.count >= 2
                && ([".cache", ".tmp", ".temp", ".cachedata", ".cached"].contains(where: name.hasSuffix)
                    || (parts.contains("fsCachedData") && UUID(uuidString: name) != nil))
        case .builds:
            return parts.count >= 4 && parts[1] == "Build" && parts[2] == "Intermediates.noindex"
                && [".o", ".d", ".dia", ".swiftdeps", ".swiftmodule", ".pcm", ".bc", ".air"]
                    .contains(where: name.hasSuffix)
        }
    }
}

struct CleanupFolderIdentity: Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let owner: uid_t
    let created: timespec

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        owner = info.st_uid
        created = info.st_birthtimespec
    }

    static func == (a: Self, b: Self) -> Bool {
        a.device == b.device && a.inode == b.inode && a.owner == b.owner
            && a.created.tv_sec == b.created.tv_sec && a.created.tv_nsec == b.created.tv_nsec
    }
}

enum CleanupFolderProblem: LocalizedError, Equatable {
    case unreadable, link, owner, structure, changed

    var errorDescription: String? {
        switch self {
        case .unreadable: "目录不存在或不可读。请检查磁盘连接和访问权限，再重新选择。"
        case .link: "请选择实际的 DerivedData 文件夹，不能使用替身、符号链接或应用包。"
        case .owner: "请选择归当前用户所有的 DerivedData 目录。"
        case .structure: "未找到编译中间文件。请选择 DerivedData 根目录或含构建日志的工程构建目录。"
        case .changed: "所选目录已更换，请重新选择后再扫描。"
        }
    }
}

struct StaleFile: Identifiable, Sendable, Equatable {
    let url: URL
    let relative: String
    let project: URL?
    let rootIdentity: CleanupFolderIdentity
    let kind: CleanKind
    let size: Int64
    let inode: UInt64
    let device: Int32
    let changeSeconds: Int
    let changeNanos: Int
    let modified: Date
    var id: String { url.path }
}
struct ScanReport: Sendable {
    var checked = 0
    var inspected = [CleanKind: Int]()
    var recent = [CleanKind: Int]()
    var buildCount = 0
    var files: [StaleFile] = []
    var inaccessible = 0
    var notices = [String]()
    var limited = false
}
struct TrashReport: Sendable {
    var moved: [StaleFile] = []
    var skipped: [StaleFile] = []
    var errors: [String] = []
}

struct CleanupEngine: Sendable {
    let library: URL
    private(set) var selectedBuilds: URL?
    private var selectedIdentity: CleanupFolderIdentity?
    private let discover: @Sendable () -> [URL]
    private var singleProject = false

    init() {
        self.init(library: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library"),
             discover: { BuildDiscovery.indexed().map(\.url) })
    }

    init(library: URL, discover: @escaping @Sendable () -> [URL] = { [] }) {
        self.discover = discover
        self.library = library.standardizedFileURL
    }
    func root(_ kind: CleanKind) -> URL {
        if kind == .builds, let selectedBuilds { return selectedBuilds }
        return library.appendingPathComponent(kind.folder, isDirectory: true).standardizedFileURL
    }
    func statFor(_ url: URL) -> stat? {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ ptr in ptr.map { Darwin.lstat($0, &info) } ?? -1 }) == 0
        else { return nil }
        return info
    }
    private func readable(_ url: URL, directory: Bool = true) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return Darwin.access(path, directory ? R_OK | X_OK : R_OK) == 0
        }
    }

    private func checkRoot(_ url: URL, expected: CleanupFolderIdentity? = nil) throws -> CleanupFolderIdentity {
        guard url.isFileURL, let st = statFor(url) else { throw CleanupFolderProblem.unreadable }
        guard st.st_mode & S_IFMT == S_IFDIR, url.resolvingSymlinksInPath().path == url.path
        else { throw CleanupFolderProblem.link }
        guard st.st_uid == getuid() else { throw CleanupFolderProblem.owner }
        guard readable(url),
            let metadata = try? url.resourceValues(forKeys: [.isPackageKey, .isAliasFileKey])
        else { throw CleanupFolderProblem.unreadable }
        guard metadata.isPackage != true, metadata.isAliasFile != true else { throw CleanupFolderProblem.link }
        let identity = CleanupFolderIdentity(st)
        guard expected == nil || expected == identity else { throw CleanupFolderProblem.changed }
        return identity
    }

    // An index hit alone grants no scope. Verify the Xcode metadata and both directories
    // independently, then enumerate only the intermediates of that one project.
    private func projectIdentity(_ project: URL) -> CleanupFolderIdentity? {
        guard let id = try? checkRoot(project) else { return nil }
        func valid(_ path: String, _ type: mode_t) -> Bool {
            let url = project.appendingPathComponent(path)
            guard let info = statFor(url), info.st_dev == id.device, info.st_uid == id.owner,
                  info.st_mode & S_IFMT == type, readable(url, directory: type == S_IFDIR) else { return false }
            return type == S_IFDIR || info.st_nlink == 1
        }
        guard valid("info.plist", S_IFREG), valid("Build", S_IFDIR),
              valid("Build/Intermediates.noindex", S_IFDIR), valid("Logs", S_IFDIR),
              ["Build", "Test"].contains(where: {
                  valid("Logs/" + $0, S_IFDIR) && valid("Logs/" + $0 + "/LogStoreManifest.plist", S_IFREG)
              }) else { return nil }
        return id
    }

    /// Only a direct project/Build/Intermediates.noindex hierarchy qualifies. Never follow a
    /// symlink or inspect arbitrary subtrees in order to recognize a chosen directory.
    func selectingBuilds(_ url: URL) throws -> Self {
        guard url.isFileURL, !url.pathComponents.contains("..") else { throw CleanupFolderProblem.link }
        let base = url.standardizedFileURL
        let identity = try checkRoot(base)
        if projectIdentity(base) == identity {
            var copy = self
            copy.selectedBuilds = base
            copy.selectedIdentity = identity
            copy.singleProject = true
            return copy
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        var denied = false
        guard
            let children = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    denied = true
                    return true
                })
        else { throw CleanupFolderProblem.unreadable }
        projects: for case let project as URL in children {
            try Task.checkCancellation()
            guard let info = try? project.resourceValues(forKeys: keys) else {
                denied = true
                continue
            }
            guard info.isDirectory == true, info.isSymbolicLink != true, info.isPackage != true else { continue }
            let build = project.appendingPathComponent("Build", isDirectory: true)
            let intermediates = build.appendingPathComponent("Intermediates.noindex", isDirectory: true)
            for part in [project, build, intermediates] {
                guard let st = statFor(part) else {
                    if errno != ENOENT { denied = true }
                    continue projects
                }
                guard st.st_mode & S_IFMT == S_IFDIR, st.st_dev == identity.device else { continue projects }
                guard st.st_uid == identity.owner, readable(part) else {
                    denied = true
                    continue projects
                }
            }
            _ = try checkRoot(base, expected: identity)
            var copy = self
            copy.selectedBuilds = base
            copy.selectedIdentity = identity
            copy.singleProject = false
            return copy
        }
        throw denied ? CleanupFolderProblem.unreadable : CleanupFolderProblem.structure
    }

    func defaultBuilds() -> Self { CleanupEngine(library: library, discover: discover) }

    private func file(_ url: URL, kind: CleanKind, cutoff: Date, rootIdentity: CleanupFolderIdentity, project: URL? = nil) -> StaleFile?
    {
        let prefix = (project?.deletingLastPathComponent() ?? root(kind)).path + "/"
        guard url.path.hasPrefix(prefix), url.path == url.standardizedFileURL.path else { return nil }
        let relative = String(url.path.dropFirst(prefix.count))
        guard kind.allowed(relative), let s = statFor(url), s.st_dev == rootIdentity.device, s.st_uid == getuid(),
            s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0,
            s.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0
        else { return nil }
        let modified = Date(
            timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
        guard modified < cutoff,
            Double(s.st_atimespec.tv_sec) + Double(s.st_atimespec.tv_nsec) / 1e9 < cutoff.timeIntervalSince1970
        else { return nil }
        return StaleFile(
            url: url, relative: relative, project: project, rootIdentity: rootIdentity, kind: kind, size: s.st_size, inode: s.st_ino,
            device: s.st_dev,
            changeSeconds: s.st_ctimespec.tv_sec, changeNanos: s.st_ctimespec.tv_nsec, modified: modified)
    }
    private func projectCandidates() -> [URL] {
        if let selectedBuilds { return singleProject ? [selectedBuilds] : [] }
        let home = library.deletingLastPathComponent().path + "/"
        let standard = root(.builds).path
        var seen = Set<String>()
        return discover().compactMap { candidate in
            guard candidate.isFileURL, !candidate.pathComponents.contains("..") else { return nil }
            let project = candidate.standardizedFileURL
            guard project.path.hasPrefix(home),
                  project.deletingLastPathComponent().path != standard,
                  !project.pathComponents.contains(where: { $0.hasPrefix(".") }),
                  seen.insert(project.path).inserted else { return nil }
            return project
        }
    }

    struct Progress: Sendable {
        let kind: CleanKind
        let checked: Int
        let hits: Int
        let buildCount: Int
    }

    func scan(cutoff: Date, progress: @Sendable (Progress) -> Void = { _ in }) throws -> ScanReport {
        var report = ScanReport()
        let fm = FileManager.default
        let props: Set<URLResourceKey> = [
            .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .isPackageKey,
        ]
        var locations: [(CleanKind, URL?)] = [(.logs, nil), (.caches, nil), (.builds, nil)]
        var projects = Set<String>()
        func update(_ kind: CleanKind) {
            progress(Progress(kind: kind, checked: report.checked, hits: report.files.count,
                              buildCount: report.buildCount))
        }
        var current = 0
        while current < locations.count {
            try Task.checkCancellation()
            let (kind, project) = locations[current]
            current += 1
            update(kind)
            if kind == .builds, project == nil {
                locations += projectCandidates().map { (.builds, $0) }
                if singleProject { continue }
            }
            let base = project ?? root(kind)
            let expected = kind == .builds ? selectedIdentity : nil
            if expected == nil, statFor(base) == nil, errno == ENOENT { continue }
            let identity: CleanupFolderIdentity
            do {
                identity = try checkRoot(base, expected: expected)
                if project != nil, projectIdentity(base) != identity { throw CleanupFolderProblem.structure }
            } catch {
                report.inaccessible += 1
                report.notices.append(kind.rawValue + " · " + base.lastPathComponent + " · " + error.localizedDescription)
                continue
            }
            let start = project == nil ? base : base.appendingPathComponent("Build/Intermediates.noindex", isDirectory: true)
            if project != nil { projects.insert(start.path) }
            report.buildCount = projects.count
            let priorCount = report.files.count
            var denied = 0
            guard
                let enumerator = fm.enumerator(
                    at: start, includingPropertiesForKeys: Array(props),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in
                        denied += 1
                        return true
                    })
            else {
                report.inaccessible += 1
                report.notices.append(kind.rawValue + " · 无法读取目录内容。")
                continue
            }
            let prefix = (project?.deletingLastPathComponent() ?? base).path.count + 1
            for case let entry as URL in enumerator {
                try Task.checkCancellation()
                report.checked += 1
                report.inspected[kind, default: 0] += 1
                if report.checked.isMultiple(of: 512) { update(kind) }
                guard let values = try? entry.resourceValues(forKeys: props) else {
                    denied += 1
                    enumerator.skipDescendants()
                    continue
                }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if values.isDirectory == true {
                    let url = entry.standardizedFileURL
                    guard values.isPackage != true else {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let dir = statFor(url), dir.st_mode & S_IFMT == S_IFDIR,
                        dir.st_dev == identity.device, dir.st_uid == identity.owner
                    else {
                        denied += 1
                        enumerator.skipDescendants()
                        continue
                    }
                    if kind == .builds {
                        let p = url.path.dropFirst(prefix).split(separator: "/")
                        if p.count == 3 && p[1] == "Build" && p[2] == "Intermediates.noindex" {
                            projects.insert(url.path)
                            report.buildCount = projects.count
                        }
                        if (p.count >= 2 && p[1] != "Build") || (p.count >= 3 && p[2] != "Intermediates.noindex") {
                            enumerator.skipDescendants()
                        }
                    }
                    continue
                }
                guard values.isRegularFile == true, let date = values.contentModificationDate else { continue }
                guard date < cutoff else {
                    report.recent[kind, default: 0] += 1
                    continue
                }
                // FileManager may enumerate /private/var as /var. Normalize before deriving relative paths.
                let url = entry.standardizedFileURL
                guard kind.allowed(String(url.path.dropFirst(prefix))),
                      let item = file(url, kind: kind, cutoff: cutoff, rootIdentity: identity, project: project)
                else { continue }
                guard readable(url, directory: false) else {
                    denied += 1
                    continue
                }
                report.files.append(item)
                if report.files.count >= 30000 {
                    report.limited = true
                    break
                }
            }
            if denied > 0 {
                report.inaccessible += denied
                report.notices.append("\(kind.rawValue) · 有 \(denied) 处无法读取或不属于当前用户。")
            }
            if (try? checkRoot(base, expected: identity)) == nil {
                report.files.removeSubrange(priorCount...)
                report.inaccessible += 1
                report.notices.append(kind.rawValue + " · 扫描时目录发生变化，已丢弃这一组结果。")
            }
            update(kind)
            if report.limited { break }
        }
        report.files.sort { $0.size > $1.size }
        return report
    }
    private func stillEligible(_ item: StaleFile, cutoff: Date) -> Bool {
        let base = item.project ?? root(item.kind)
        let id = item.rootIdentity
        if let project = item.project {
            guard item.kind == .builds,
                  item.relative.hasPrefix(project.lastPathComponent + "/Build/Intermediates.noindex/"),
                  projectIdentity(project) == id else { return false }
        }
        let parent = item.project?.deletingLastPathComponent() ?? base
        guard item.kind != .builds || selectedIdentity == nil || selectedIdentity == id,
            let rootStat = statFor(base), rootStat.st_mode & S_IFMT == S_IFDIR,
            rootStat.st_uid == getuid(), CleanupFolderIdentity(rootStat) == id,
            item.kind.allowed(item.relative), item.url.path == parent.path + "/" + item.relative,
            item.url.resolvingSymlinksInPath().path == item.url.path, readable(base)
        else { return false }
        var directory = parent
        for component in item.relative.split(separator: "/").dropLast() {
            directory.appendPathComponent(String(component), isDirectory: true)
            guard let dir = statFor(directory), dir.st_mode & S_IFMT == S_IFDIR,
                dir.st_dev == id.device, dir.st_uid == id.owner, readable(directory)
            else { return false }
        }
        return readable(item.url, directory: false)
            && file(item.url, kind: item.kind, cutoff: cutoff, rootIdentity: id, project: item.project) == item
    }

    func trash(
        _ candidates: [StaleFile], cutoff: Date, progress: @Sendable (Int) -> Void = { _ in },
        chromeRunning: () -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty
        },
        move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> TrashReport {
        var result = TrashReport()
        let projects = candidates.contains { $0.project != nil } ? Set(projectCandidates().map(\.path)) : []
        var chromeSkipped = 0
        for (i, item) in candidates.enumerated() {
            if Task.isCancelled {
                result.skipped.append(item)
                continue
            }
            if i % 20 == 0 { progress(i) }
            if item.kind == .caches, RecognizedCache.requiresChromeClosed(item.relative), chromeRunning() {
                result.skipped.append(item)
                chromeSkipped += 1
                continue
            }
            guard item.project.map({ projects.contains($0.path) }) ?? true,
                  stillEligible(item, cutoff: cutoff), !Task.isCancelled else {
                result.skipped.append(item)
                continue
            }
            do {
                try move(item.url)
                result.moved.append(item)
            } catch {
                result.skipped.append(item)
                if result.errors.count < 5 {
                    result.errors.append(item.relative + " · " + error.localizedDescription)
                }
            }
        }
        if chromeSkipped > 0 {
            result.errors.insert("Chrome 正在运行，已跳过 " + String(chromeSkipped) + " 项。退出 Chrome 后请重新扫描。", at: 0)
        }
        return result
    }
}
