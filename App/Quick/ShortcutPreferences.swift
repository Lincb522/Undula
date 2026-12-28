import AppKit
import SwiftUI

struct ShortcutPreferences: View {
    let store: ShortcutStore
    @State private var query = ""
    @State private var confirmReset = false
    @State private var feedback: String?

    private var matches: [QuickAction] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return QuickAction.allCases.filter { action in
            guard !words.isEmpty else { return true }
            let detail = [action.group, action.title, action.keywords, store.binding(for: action)?.display ?? ""]
                .joined(separator: " ")
            return words.allSatisfy { detail.localizedStandardContains(String($0)) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("快捷键").font(.system(size: 21, weight: .bold)).fixedSize()
                Spacer(minLength: 8)
                ShortcutSearch(query: $query)
                Button {
                    stopRecording()
                    confirmReset = true
                } label: {
                    Label("恢复默认", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(SoftPress())
                .alert("恢复所有默认快捷键？", isPresented: $confirmReset) {
                    Button("取消", role: .cancel) {}
                    Button("恢复默认", role: .destructive) {
                        feedback = nil
                        store.restoreDefaults()
                    }
                } message: {
                    Text("自定义快捷键将被替换，收藏保持不变。")
                }
            }
            HStack(spacing: 7) {
                if let feedback {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.goldLine)
                    SingleLineText(feedback)
                } else if store.recording != nil {
                    Text("按住至少两个修饰键（⌃ ⌥ ⇧ ⌘），再按一个键。按 Esc 取消。").fixedSize()
                } else {
                    Text("Undula 运行时，快捷键在其他 App 里也有效。点星标收藏常用操作。").fixedSize()
                }
            }
            .foregroundStyle(feedback == nil ? Color.subtle : Color.onSurface)
            .font(.system(size: 12.5))
            .frame(height: 18)

            let actions = matches
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(actions.enumerated(), id: \.element.id) { index, action in
                        if index == 0 || actions[index - 1].group != action.group {
                            HStack(spacing: 10) {
                                Text(action.group).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.subtle).fixedSize()
                                Rectangle().fill(Color.separatorLine).frame(height: 1)
                            }
                            .padding(.top, index == 0 ? 0 : 10).frame(minHeight: 24)
                        }
                        ShortcutRow(action: action, store: store, feedback: $feedback)
                    }
                }
                .padding(.trailing, 14)
            }
            .id(query)
            .overlay {
                if actions.isEmpty {
                    Text("没有匹配的操作").foregroundStyle(Color.subtle).font(.system(size: 14))
                }
            }
        }
        .onChange(of: query) { stopRecording() }
        .onDisappear { stopRecording() }
    }

    private func stopRecording() {
        feedback = nil
        if store.recording != nil { store.stopRecording() }
    }
}

private struct ShortcutSearch: View {
    @Binding var query: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
            TextField("搜索操作或快捷键", text: $query)
                .textFieldStyle(.plain).focused($focused)
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                }
                .buttonStyle(SoftPress()).accessibilityLabel("清空搜索")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 11).frame(width: 210, height: 32)
        .background(Color.canvasBase, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.onSurface.opacity(focused ? 0.4 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct ShortcutRow: View {
    let action: QuickAction
    let store: ShortcutStore
    @Binding var feedback: String?
    private var recording: Bool { store.recording == action }

    var body: some View {
        let binding = store.binding(for: action)
        let favorite = store.isFavorite(action)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: action.symbol).font(.system(size: 15, weight: .medium))
                    .frame(width: 24).accessibilityHidden(true)
                SingleLineText(action.title).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 6)
                if action != .palette {
                    Button { store.toggleFavorite(action) } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(favorite ? Color.goldLine : Color.subtle)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(QuietButton())
                    .help(favorite ? "取消收藏" : "收藏到快捷操作")
                    .accessibilityLabel((favorite ? "取消收藏" : "收藏") + action.title)
                }
                Button {
                    feedback = nil
                    if recording { store.stopRecording() } else { store.startRecording(action) }
                } label: {
                    Text(recording ? "按下组合键" : binding?.display ?? "录制")
                        .font(recording || binding == nil ? .system(size: 12.5, weight: .medium) : .value(14))
                        .foregroundStyle(recording || binding != nil ? Color.onSurface : Color.subtle)
                        .fixedSize().padding(.horizontal, 10).frame(minWidth: 106, minHeight: 30)
                        .background(recording ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 9))
                }
                .buttonStyle(SoftPress())
                .help(recording ? "按 Esc 取消" : "录制快捷键")
                .accessibilityLabel(recording ? "取消录制" : "为\(action.title)录制快捷键")
                .accessibilityValue(binding?.display ?? "未设置")
                .background {
                    if recording {
                        ShortcutCapture(receive: receive, cancel: cancel)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onScrollVisibilityChange(threshold: 0.1) { visible in
                    if !visible { cancel() }
                }
                Button {
                    cancel()
                    feedback = store.set(nil, for: action)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.subtle).frame(width: 26, height: 28)
                }
                .buttonStyle(QuietButton()).help("清除快捷键")
                .accessibilityLabel("清除\(action.title)的快捷键")
                .disabled(binding == nil).opacity(binding == nil ? 0 : 1)
            }
            .frame(minHeight: 41)
            if let issue = store.issue(for: action), !recording {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.goldLine)
                    SingleLineText(issue)
                }
                .font(.system(size: 12.5)).padding(.leading, 33).padding(.bottom, 8)
            }
        }
    }

    private func cancel() {
        guard recording else { return }
        feedback = nil
        store.stopRecording()
    }

    private func receive(_ event: NSEvent) {
        guard recording else { return }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty {
            cancel()
        } else if let chord = KeyChord(event: event) {
            feedback = store.set(chord, for: action)
        } else {
            feedback = "请按住至少两个修饰键，再按字母、数字或功能键。按 Esc 取消。"
        }
    }
}

/// A local monitor runs before menu shortcuts and the settings pane's Escape button.
/// Install it only while this recorder owns the key window's first responder.
private struct ShortcutCapture: NSViewRepresentable {
    let receive: (NSEvent) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView() }
    func updateNSView(_ view: CaptureView, context: Context) {
        view.receive = receive
        view.cancel = cancel
    }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) {
        view.detach()
    }

    final class CaptureView: NSView {
        var receive: ((NSEvent) -> Void)?
        var cancel: (() -> Void)?
        private var monitor: Any?
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { detach(); return }
            guard window.isKeyWindow, window.makeFirstResponder(self) else {
                DispatchQueue.main.async { [weak self] in self?.cancel?() }
                return
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(stop), name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self, let owner = self.window, owner.isKeyWindow, owner.firstResponder === self,
                      event.window === owner else { return event }
                if event.type == .keyDown {
                    if !event.isARepeat { self.receive?(event) }
                    return nil
                }
                if !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { self.stop() }
                return event
            }
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            stop()
            return true
        }

        @objc private func stop() {
            let onCancel = cancel
            detach()
            onCancel?()
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self)
            receive = nil
            cancel = nil
        }
    }
}
