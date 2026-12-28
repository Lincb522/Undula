import AppKit
import Darwin
import Foundation

/// The preview is a suggestion only. The scoped policy below is also run at the trash boundary.
struct MoleItem: Identifiable, Sendable, Equatable {
    let url: URL
    let path: String
    let name: String
    let category: String
    let size: Int64
    let isDirectory: Bool
    let reason: String?
    fileprivate let identity: String
    fileprivate let content: [MoleNode]
    var id: String { url.path }
}

private struct MoleNode: Equatable, Sendable {
    let relative: String
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanos: Int
}

struct MoleReport: Sendable {
    var items: [MoleItem] = []
    var issues: [String] = []
}

struct MoleOutcome: Sendable {
    var moved = Set<String>()
    var issues = [String]()
}

enum MoleFormatError: LocalizedError {
    case invalid
    var errorDescription: String? { "Mole 返回的清单不完整，请重新扫描。" }
}

/// V1.78.0 emit_deduplicated_dry_run_ledger emits seven NUL-terminated fields. Do not
/// split user paths on whitespace, line endings or the '#' used in the human export.
private struct MoleRecord {
    let identity: String
    let size: Int64
    let section: String
    let path: String

    static func decode(_ data: Data, issues: inout [String]) throws -> [Self] {
        var rows = [Self]()
        var cursor = data.startIndex
        var skipped = 0
        var sum: Int64 = 0
        func field() throws -> String {
            guard let end = data[cursor...].firstIndex(of: 0), end - cursor < 8192,
                  let value = String(data: data[cursor..<end], encoding: .utf8) else { throw MoleFormatError.invalid }
            cursor = end + 1
            return value
        }
        while cursor < data.endIndex {
            try Task.checkCancellation()
            let identity = try field(), size = try field(), count = try field(), known = try field()
            let section = try field(), path = try field(), coveredBy = try field()
            guard let kb = Int64(size), kb >= 0, kb <= (Int64.max - sum) / 1024,
                  let n = Int(count), n > 0, known == "true" || known == "false",
                  path.hasPrefix("/"), !identity.isEmpty, !section.isEmpty else { throw MoleFormatError.invalid }
            guard coveredBy.isEmpty else { continue }
            guard known == "true" else { skipped += 1; continue }
            guard kb > 0 else { continue }
            let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  path.rangeOfCharacter(from: .controlCharacters) == nil else { skipped += 1; continue }
            sum += kb * 1024
            rows.append(Self(identity: identity, size: kb * 1024, section: section, path: path))
        }
        if skipped > 0 { issues.append("\(skipped) 项的路径或大小无法确认，未计入预览。") }
        return rows.sorted { $0.path.utf8.count < $1.path.utf8.count }
    }
}

struct MolePolicy: Sendable {
    private let home: String
    private let clang: String?
    private let processes: @Sendable () -> Set<String>?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         cache: URL? = MolePolicy.systemCache(),
         processes: @escaping @Sendable () -> Set<String>? = { MolePolicy.activeProcesses() }) {
        self.home = home.resolvingSymlinksInPath().path
        clang = cache?.resolvingSymlinksInPath().appendingPathComponent("clang/ModuleCache").path
        self.processes = processes
    }

    static func systemCache() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard count > 1, count <= buffer.count else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    }

    static func activeProcesses() -> Set<String>? {
        guard let table = try? ProcessReader.processTable() else { return nil }
        var names = Set(table.map {
            withUnsafeBytes(of: $0.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self).lowercased() }
        })
        for app in NSWorkspace.shared.runningApplications {
            if let bundle = app.bundleIdentifier { names.insert(bundle.lowercased()) }
            if let name = app.localizedName { names.insert(name.lowercased()) }
            if let name = app.executableURL?.lastPathComponent { names.insert(name.lowercased()) }
        }
        return names
    }

    private func attributes(_ url: URL) -> stat? {
        var s = stat()
        guard url.withUnsafeFileSystemRepresentation({ p in p.map { lstat($0, &s) } ?? -1 }) == 0,
              s.st_uid == getuid(), [S_IFREG, S_IFDIR].contains(s.st_mode & S_IFMT) else { return nil }
        return s
    }

    private func node(_ url: URL, _ st: stat, _ device: Int32, _ relative: String) -> MoleNode? {
        let dir = st.st_mode & S_IFMT == S_IFDIR
        guard st.st_dev == device, dir || st.st_nlink == 1,
              st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0,
              access(url.path, dir ? R_OK | X_OK : R_OK) == 0 else { return nil }
        return MoleNode(relative: relative, inode: st.st_ino, size: st.st_size,
                        seconds: st.st_ctimespec.tv_sec, nanos: st.st_ctimespec.tv_nsec)
    }

    /// Include hidden files. A directory mtime alone does not cover edits to files several levels down.
    private func snapshot(_ url: URL, info: stat) throws -> [MoleNode]? {
        guard let first = node(url, info, info.st_dev, ""),
              access(url.deletingLastPathComponent().path, W_OK | X_OK) == 0 else { return nil }
        var entries = [first]
        guard info.st_mode & S_IFMT == S_IFDIR else { return entries }
        var failed = false
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [],
                    errorHandler: { _, _ in failed = true; return false }) else { return nil }
        for case let child as URL in walk {
            try Task.checkCancellation()
            let relative = String(child.path.dropFirst(url.path.count + 1))
            guard entries.count < 100_000, ![".git", ".svn", ".hg"].contains(child.lastPathComponent),
                  !["app", "xcodeproj", "xcworkspace", "xcarchive", "photoslibrary"].contains(child.pathExtension.lowercased()),
                  let st = attributes(child), let childNode = node(child, st, info.st_dev, relative)
            else { return nil }
            entries.append(childNode)
        }
        return failed ? nil : entries.sorted { $0.relative < $1.relative }
    }

    private struct Scope {
        var group: String
        var owner: String?
        var reason: String?
        var label: String?
    }

    private func scope(_ path: String, _ section: String, _ live: Set<String>?) -> Scope {
        let relative = String(path.dropFirst(home.count + 1))
        let parts = relative.split(separator: "/").map(String.init)
        let last = parts.last ?? ""
        let parent = parts.dropLast().last ?? ""
        if path == clang {
            let tools: Set<String> = ["xcode", "xcodebuild", "swift-frontend", "clang", "clangd", "swiftc",
                                      "xctest", "xctrunner", "xcdoc", "xcbbuildservice", "sourcekit-lsp", "sourcekitservice"]
            let busy = live?.isDisjoint(with: tools) != true
            return Scope(group: "开发工具", reason: busy ? "编译工具正在使用" : nil, label: "Clang 模块缓存")
        }
        if relative.hasPrefix("Library/Developer/CoreSimulator/") {
            return Scope(group: "模拟器", reason: "保留设备数据", label: "模拟器 · " + last)
        }
        if relative.hasPrefix("Library/Developer/") {
            return Scope(group: "开发工具", reason: "保留工程和设备数据")
        }
        if relative.hasPrefix("Library/Logs/") || relative.hasPrefix(".npm/_logs/") {
            let file = [".ips", ".log", ".log.gz", ".diag", ".crash", ".spin"].contains(where: last.lowercased().hasSuffix)
            return Scope(group: "日志", reason: file ? nil : "仅处理单个日志文件")
        }
        if parts.count >= 3 && parts.starts(with: ["Library", "Caches"]) {
            let app = parts[2]
            if ["GameKit", "PassKit", "GeoServices", "WeType", "INSTALLATION", "CACHEDIR.TAG"].contains(app) {
                return Scope(group: "应用缓存", reason: "保留服务和输入法数据")
            }
            if app == "Google" {
                guard parts.count >= 6, parts[3] == "Chrome", ["Cache", "Code Cache", "GPUCache"].contains(parts[5])
                else { return Scope(group: "浏览器", reason: "保留浏览器配置") }
                return Scope(group: "浏览器", owner: "Google Chrome", label: "Chrome · " + last)
            }
            return Scope(group: "应用缓存", owner: app)
        }
        if parts.count >= 5 && parts.starts(with: ["Library", "Application Support"]) {
            let app = parts[2]
            let browser = section == "Browsers"
            let group = browser ? "浏览器" : "应用缓存"
            let graphics = ["GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache", "GrShaderCache"]
            let web = (parent == "Cache" && ["Cache_Data", "No_Vary_Search"].contains(last))
                || (parent == "Code Cache" && ["js", "wasm", "electron-preload"].contains(last))
            if web || graphics.contains(parent) || graphics.contains(last) {
                let owner = app == "Google" ? "Google Chrome" : app
                return Scope(group: group, owner: owner, label: "\(owner) · \(parent) / \(last)")
            }
            return Scope(group: group, reason: "保留应用数据和更新文件", label: "\(app) · \(last)")
        }
        if last == "CACHEDIR.TAG" { return Scope(group: "开发工具", reason: "保留缓存目录标记") }
        if relative.hasPrefix(".cache/uv/") || relative.hasPrefix(".npm/_cacache/") {
            return Scope(group: "开发工具", owner: parts[1])
        }
        return Scope(group: section == "Developer tools" ? "开发工具" : "其他",
                     reason: "此位置仅供查看")
    }

    private func item(url: URL, identity: String, size: Int64, section: String, live: Set<String>?) throws -> MoleItem? {
        let path = url.path
        guard (path.hasPrefix(home + "/") && !path.hasPrefix(home + "/.Trash/")) || path == clang,
              url.resolvingSymlinksInPath().path == path,
              let st = attributes(url), identity == "inode:\(st.st_dev):\(st.st_ino)" else { return nil }
        let dir = st.st_mode & S_IFMT == S_IFDIR
        let rule = scope(path, section, live)
        var reason = rule.reason
        if reason == nil, live == nil { reason = "无法检查正在运行的应用" }
        if let owner = rule.owner, live?.contains(owner.lowercased()) == true { reason = "应用正在运行" }
        if rule.group == "日志" && dir { reason = "保留日志文件夹" }
        var content = [MoleNode]()
        if reason == nil {
            if let snapshot = try snapshot(url, info: st) { content = snapshot }
            else { reason = "目录含链接或受保护的内容" }
        }
        return MoleItem(url: url, path: path == clang ? path : "~" + path.dropFirst(home.count),
                        name: rule.label ?? url.lastPathComponent, category: rule.group, size: size, isDirectory: dir,
                        reason: reason, identity: identity, content: content)
    }

    func inspect(_ data: Data) throws -> MoleReport {
        var report = MoleReport()
        let live = processes()
        var seen = Set<String>(), paths = Set<String>()
        var excluded = 0
        for row in try MoleRecord.decode(data, issues: &report.issues) {
            try Task.checkCancellation()
            // The Darwin user cache has both /var and /private/var spellings. Resolve
            // just that system alias, never a symlink chosen by a candidate.
            let path = row.path.hasPrefix("/private/var/") ? String(row.path.dropFirst(8)) : row.path
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard !seen.contains(row.identity), !paths.contains(path) else { continue }
            var parent = path[...]
            var nested = false
            while let slash = parent.lastIndex(of: "/") {
                parent = parent[..<slash]
                if paths.contains(String(parent)) { nested = true; break }
            }
            if nested { continue }
            guard let entry = try item(url: url, identity: row.identity, size: row.size, section: row.section, live: live)
            else { excluded += 1; continue }
            paths.insert(path)
            seen.insert(row.identity)
            report.items.append(entry)
        }
        if excluded > 0 { report.issues.append("\(excluded) 项已变化、是链接或不在当前用户的扫描范围，未计入预览。") }
        report.items.sort { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }
        return report
    }

    func move(_ confirmed: [MoleItem], verified: [MoleItem], move: @Sendable (URL) throws -> Void) -> MoleOutcome {
        let fresh = Dictionary(verified.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result = MoleOutcome()
        for original in confirmed {
            if Task.isCancelled { break }
            guard original.reason == nil, fresh[original.id] == original, !result.moved.contains(original.id),
                  let current = try? item(url: original.url, identity: original.identity, size: original.size,
                        section: original.category == "浏览器" ? "Browsers" : "User essentials", live: processes()),
                  current == original, !Task.isCancelled else {
                result.issues.append("已跳过 \(original.path)，文件、权限或使用状态已变化。")
                continue
            }
            do {
                try move(original.url)
                result.moved.insert(original.id)
            } catch {
                result.issues.append(original.path + " · " + error.localizedDescription)
            }
        }
        return result
    }
}
