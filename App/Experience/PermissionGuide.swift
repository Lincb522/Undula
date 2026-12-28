import ActivityKit
import AppKit
import SwiftUI

/// Reading the guide never starts a recorder, enables input statistics, scans a directory
/// or requests administrator rights. Only explicit actions change the corresponding feature.
struct PermissionGuide: View {
    let model: Monitor
    var embedded = false

    @State private var activitiesEnabled: Bool?
    @State private var refreshedAt: Date?
    @State private var settingsUnavailable = false
    @State private var folderCheck: FolderCheck?
    @State private var selection: DirectoryRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold)).frame(width: 34, height: 34)
                    .background(Color.sunny, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text(embedded ? "可选功能" : "权限与访问")
                    .font(.system(size: embedded ? 18 : 21, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let refreshedAt {
                    Text(refreshedAt, format: .dateTime.hour().minute().second())
                        .font(.value(11.5)).monospacedDigit()
                        .foregroundStyle(Color.subtle)
                        .accessibilityLabel("上次刷新")
                }
                Button {
                    refresh(manual: true)
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress()).help("重新检查系统实时活动和构建目录")
            }
            .lineLimit(1)
            if !embedded {
                Text("查看 CPU、内存、网速和电量无需额外授权。")
                    .font(.system(size: 13)).foregroundStyle(Color.subtle)
                    .padding(.top, 11)
            }
            Spacer(minLength: 8)
            accessRow(
                "keyboard", title: "键鼠统计",
                note: model.usage.enabled ? "暂停后，鼠标移动和滚动距离也会停止统计。" : "按键、点击和滚动次数只存本机，不记录输入内容。"
            ) {
                action(model.usage.enabled ? "暂停" : "开启") { model.usage.setEnabled(!model.usage.enabled) }
            }
            divider
            accessRow("timer", title: "实时活动", note: activityNote) {
                if #available(macOS 27.3, *) {
                    if activitiesEnabled == true {
                        action(model.liveEnabled ? "停用" : "启用") { model.liveEnabled.toggle() }
                    } else {
                        action("系统设置", external: true) { openSettings() }
                    }
                } else {
                    designation("不可用")
                }
            }
            divider
            accessRow("folder", title: "Xcode 构建目录", note: directoryNote) {
                if model.tasks.usesCustomDirectory {
                    Menu {
                        Button("恢复自动查找") {
                            model.tasks.useAutomaticDirectory()
                            folderCheck = nil
                            selection = DirectoryRequest(url: model.tasks.root, userChosen: false)
                        }
                        Button("更换目录") { chooseDirectory() }
                    } label: {
                        Label("目录选项", systemImage: "chevron.down")
                            .font(.system(size: 12.5, weight: .semibold))
                            .fixedSize().frame(minWidth: 86, minHeight: 32)
                            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                } else {
                    action("选择目录") { chooseDirectory() }
                }
            }
            .help(model.tasks.root.path)
            divider
            accessRow("sparkles", title: "清理缓存", note: "刷新系统文件缓存时需要管理员授权。") {
                if embedded {
                    designation("每次确认")
                } else {
                    action("去清理", external: true) { model.select(.cleanup) }
                }
            }
            divider
            accessRow("fan", title: "风扇控制", note: "首次安装调速服务需要管理员授权。") {
                if embedded { designation("风扇页设置") } else { action("风扇设置", external: true) { model.select(.fans) } }
            }
            Spacer(minLength: 2)
        }
        .onAppear { refresh(manual: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh(manual: false)
        }
        .task(id: selection) {
            guard let selection else { return }
            if !selection.userChosen && !model.tasks.usesCustomDirectory {
                _ = await model.tasks.buildReport()
                guard !Task.isCancelled, self.selection == selection else { return }
                folderCheck = nil
                self.selection = nil
                return
            }
            let result = await Task.detached(priority: .utility) { FolderCheck(url: selection.url) }.value
            guard !Task.isCancelled, self.selection == selection else { return }
            if selection.userChosen && result.failure == nil {
                model.tasks.setDirectory(selection.url, manual: true)
            }
            folderCheck = result
            self.selection = nil
        }
    }

    private func accessRow<Control: View>(
        _ symbol: String, title: String, note: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: embedded ? 10 : 14) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium)).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold)).fixedSize()
                SingleLineText(note).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize().accessibilityHint(title)
        }
        .frame(minHeight: 50)
    }

    private var divider: some View {
        Group {
            Spacer(minLength: 3)
            Rectangle().fill(Color.separatorLine).frame(height: 1)
            Spacer(minLength: 3)
        }
    }

    private func action(_ label: String, external: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 12.5, weight: .semibold))
                if external {
                    Image(systemName: "arrow.up.right").font(.system(size: 10.5, weight: .bold))
                }
            }
            .fixedSize().frame(minWidth: 86, minHeight: 32)
            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
        }
        .buttonStyle(SoftPress())
    }

    private func designation(_ value: String) -> some View {
        Text(value).font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.subtle).fixedSize().frame(minWidth: 86, minHeight: 30)
    }

    private var activityNote: String {
        if #available(macOS 27.3, *) {
            if settingsUnavailable { return "请在「系统设置」里查看实时活动。" }
            guard let activitiesEnabled else { return "正在检查实时活动" }
            guard activitiesEnabled else { return "系统未开启实时活动，仍可记录性能。" }
            return model.liveEnabled ? "记录性能时，可在实时活动里查看进度。" : "开启后，可以查看性能记录的进度。"
        }
        return "需要 macOS 27.3 或更高版本。"
    }

    private var directoryNote: String {
        let root = model.tasks.root
        if selection != nil { return "正在检查文件夹" }
        if let folderCheck {
            if let failure = folderCheck.failure { return failure }
            if folderCheck.url == root { return "手动选择 · " + root.lastPathComponent }
        }
        if model.tasks.usesCustomDirectory { return "手动选择 · " + root.lastPathComponent }
        if !model.tasks.buildSources.isEmpty { return model.tasks.sourceLabel }
        return "自动查找 Xcode 设置和本机索引中的构建记录。"
    }

    private func refresh(manual: Bool) {
        if #available(macOS 27.3, *) {
            activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        }
        settingsUnavailable = false
        if manual {
            refreshedAt = Date()
            selection = DirectoryRequest(url: model.tasks.root, userChosen: false)
        }
    }

    private func openSettings() {
        let workspace = NSWorkspace.shared
        guard let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences"),
            workspace.open(settings)
        else {
            settingsUnavailable = true
            return
        }
    }

    private func chooseDirectory() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = false
        picker.message = "选择 DerivedData 文件夹，或其中包含 Logs 的工程文件夹。"
        picker.prompt = "选择目录"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        selection = DirectoryRequest(url: url.standardizedFileURL, userChosen: true)
    }

    private struct DirectoryRequest: Equatable, Sendable {
        let url: URL
        let userChosen: Bool
    }

    /// Check just the selected folder, without enumerating build records or reading logs.
    private struct FolderCheck: Sendable {
        let url: URL
        let failure: String?
        init(url: URL) {
            self.url = url
            do {
                let status = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
                switch (status.isDirectory, status.isReadable) {
                case (true, true): failure = nil
                case (true, _): failure = "无法读取这个文件夹，请重新选择。"
                default: failure = "请选择文件夹。"
                }
            } catch {
                failure = "找不到这个文件夹，或没有读取权限。"
            }
        }
    }
}
