import AppKit
import CryptoKit
import Darwin
import Foundation

/// Manages only the two files created by Undula. A pre-existing vendor service
/// remains usable through FanBridge and is never replaced or removed here.
enum FanService {
    enum Action: Sendable {
        case install, start, remove
        var prompt: String {
            switch self {
            case .install: return "Undula 要安装并启动 MacFanPro 风扇服务。服务会随系统启动，风扇仍由系统自动控制。"
            case .start: return "Undula 要启动已安装的 MacFanPro 风扇服务。"
            case .remove: return "Undula 要停止并移除由它安装的 MacFanPro 风扇服务。"
            }
        }
    }

    static let digest = "48919c27df527aa1aa908562f603ff7230141a696daa4c43c04a82fabc20be6d"
    static let plist = "/Library/LaunchDaemons/\(FanBridge.label).plist"

    static func configuration(owner: uid_t) -> Data {
        // Keep the wire-compatible name, binary and arguments. The comment and
        // association also distinguish our registration from the vendor's.
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(FanBridge.label)</string>
          <key>ProgramArguments</key><array>
            <string>\(FanBridge.tool)</string><string>daemon</string>
            <string>--owner-uid</string><string>\(owner)</string>
          </array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><true/>
          <key>AssociatedBundleIdentifiers</key><array><string>local.qifu.monitor</string></array>
          <key>Comment</key><string>Installed by Undula 1</string>
        </dict></plist>
        """.utf8)
    }

    static func managed(owner: uid_t = getuid()) -> Bool {
        var st = stat()
        guard lstat(plist, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == 0, st.st_mode & 0o022 == 0, st.st_size < 8192 else { return false }
        return (try? Data(contentsOf: URL(fileURLWithPath: plist))) == configuration(owner: owner)
    }

    static func resource(bundle: Bundle = .main) -> URL? {
        guard let file = bundle.url(forResource: "macfanpro-arm64", withExtension: "bin"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { return nil }
        return file
    }

    // No command, output path, user ID or RPM comes from an editable control.
    // Absolute paths only. Never execute the user-writable bundle payload as root:
    // first stage a bounded copy in a new root-only directory, then verify that copy.
    static func script(for action: Action, source: URL?, owner: uid_t) -> String? {
        guard owner > 0, owner != .max else { return nil }
        let setup = """
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        umask 077
        cd /
        tool='\(FanBridge.tool)'
        config='\(plist)'
        job='system/\(FanBridge.label)'
        socket='\(FanBridge.socketPath)'
        expected='\(digest)'
        checkedPath() {
          [ ! -L "$1" ] && [ "$(/usr/bin/stat -f %u "$1")" = 0 ] || exit 71
          mode=$(/usr/bin/stat -f %Lp "$1")
          [ "$((0$mode & 022))" = 0 ] || exit 71
        }
        matches() {
          hash=$(/usr/bin/shasum -a 256 < "$1") || exit 72
          [ "${hash%% *}" = "$expected" ] || exit 72
        }
        configuration() {
          printf '%s' '\(configuration(owner: owner).base64EncodedString())' | /usr/bin/base64 -D
        }
        for d in /usr /usr/local /usr/local/bin /Library /Library/LaunchDaemons; do
          if [ ! -e "$d" ] && [ ! -L "$d" ]; then
            case "$d" in /usr/local|/usr/local/bin) /bin/mkdir -m 755 "$d";; *) exit 71;; esac
          fi
          [ -d "$d" ] || exit 71
          checkedPath "$d"
        done
        """ + "\n"
        let owned = """
        for f in "$tool" "$config"; do
          [ -f "$f" ] || exit 73
          checkedPath "$f"
        done
        configuration | /usr/bin/cmp -s - "$config" || exit 73
        matches "$tool"
        """ + "\n"
        switch action {
        case .install:
            guard let source, source.isFileURL, source.path.hasPrefix("/"),
                  !source.path.contains("\n"), !source.path.contains("\r") else { return nil }
            let path = source.path.replacingOccurrences(of: "'", with: "'\\''")
            return setup + """
            for f in "$tool" "$config" "$socket"; do
              [ ! -e "$f" ] && [ ! -L "$f" ] || exit 73
            done
            if /bin/launchctl print "$job" >/dev/null 2>&1; then exit 73; fi
            src='\(path)'
            [ -f "$src" ] && [ ! -L "$src" ] || exit 72
            stage=$(/usr/bin/mktemp -d /usr/local/bin/.undula.XXXXXXXX)
            placed=0
            registered=0
            cleanup() {
              if [ "$registered" = 1 ] && [ "$stage/job" -ef "$config" ]; then /bin/rm -f "$config"; fi
              if [ "$placed" = 1 ] && [ "$stage/tool" -ef "$tool" ]; then /bin/rm -f "$tool"; fi
              /bin/rm -f "$stage/tool" "$stage/job"
              /bin/rmdir "$stage"
            }
            trap cleanup EXIT
            /bin/dd if="$src" of="$stage/tool" bs=65536 count=64 2>/dev/null || exit 72
            matches "$stage/tool"
            configuration > "$stage/job"
            /usr/bin/plutil -lint "$stage/job" >/dev/null || exit 72
            /usr/sbin/chown root:wheel "$stage/tool" "$stage/job"
            /bin/chmod 0755 "$stage/tool"
            /bin/chmod 0644 "$stage/job"
            /usr/bin/codesign --verify --strict "$stage/tool" || exit 72
            /bin/ln -h "$stage/tool" "$tool" || exit 73
            placed=1
            /bin/ln -h "$stage/job" "$config" || exit 73
            registered=1
            /bin/launchctl bootstrap system "$config" || exit 74
            registered=0
            placed=0
            """
        case .start:
            return setup + owned + """
            if /bin/launchctl print "$job" >/dev/null 2>&1; then
              /bin/launchctl kickstart "$job" || exit 74
            else
              [ ! -e "$socket" ] && [ ! -L "$socket" ] || exit 73
              /bin/launchctl bootstrap system "$config" || exit 74
            fi
            """
        case .remove:
            return setup + owned + """
            if /bin/launchctl print "$job" >/dev/null 2>&1; then
              /bin/launchctl bootout "$job" || exit 75
            fi
            if /bin/launchctl print "$job" >/dev/null 2>&1; then exit 75; fi
            """ + "\n" + owned + """
            /bin/rm "$config" "$tool"
            """
        }
    }

    static func run(_ action: Action) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let uid = getuid()
            guard uid != 0, uid == geteuid(), !FanBridge.otherAppOpen, FanSensor.read().automatic else {
                return "先让系统自动控制风扇，再管理服务。"
            }
            if action != .install {
                guard managed(owner: uid) else { return "这份服务不属于 Undula，未做更改。" }
                do {
                    try FanBridge.validateInstallation()
                    guard action == .remove, try FanBridge.state().idle else {
                        return "服务正在使用中，请先恢复自动。"
                    }
                } catch FanBridge.Issue.offline {
                    guard !FileManager.default.fileExists(atPath: FanBridge.socketPath) else {
                        return "服务仍在运行，暂时无法确认控制状态。"
                    }
                } catch { return "服务状态发生变化，请重新检测。" }
            }
            guard let command = script(for: action, source: action == .install ? resource() : nil, owner: uid)
            else { return "找不到匹配的内置风扇服务，请检查应用包。" }
            let result = authorize(command, prompt: action.prompt)
            if let error = message(for: result) { return error }
            if action == .remove { return "风扇服务已移除。" }
            for _ in 0..<24 {
                if (try? FanBridge.validateInstallation()) != nil, (try? FanBridge.state()) != nil {
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return "服务已安装，尚未连上。请重新检测，或在系统设置中检查后台项目。"
        }.value
    }

    static let authorizationScript = """
        on run argv
            try
                do shell script (item 1 of argv) with administrator privileges with prompt (item 2 of argv)
                return "ok"
            on error errorText number errorNumber
                return errorNumber as string
            end try
        end run
        """

    // macOS displays the system authentication panel. No credentials enter Undula.
    private static func authorize(_ command: String, prompt: String) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", authorizationScript, command, prompt]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        task.standardOutput = pipe
        do { try task.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else { return "" }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func message(for result: String) -> String? {
        switch result {
        case "ok": nil
        case "-128": "已取消授权。"
        case "71": "系统安装目录不可用，未更改现有权限。"
        case "72": "风扇组件校验失败，请检查应用包。"
        case "73": "已存在其他服务或配置，未覆盖。"
        case "74": "系统未启动服务，请检查后台项目后重试。"
        case "75": "服务尚未停止，已保留安装文件。"
        default: "未能完成系统授权或服务配置，请重试。"
        }
    }
}
