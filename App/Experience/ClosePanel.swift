import AppKit
import SwiftUI

enum CloseBehavior: String, Identifiable, CaseIterable {
    case ask, background, quit
    var id: Self { self }
    var title: String {
        switch self {
        case .ask: "每次询问"
        case .background: "后台运行"
        case .quit: "完全退出"
        }
    }
}

extension ExperiencePreferences {
    func rememberClose(_ choice: CloseBehavior, remember: Bool) {
        guard remember, choice != .ask else { return }
        closeBehavior = choice
    }
}

/// A real sheet keeps focus, Esc and ⌘W separate from any editor underneath it.
@MainActor final class ClosePanel: NSPanel {
    static let size = CGSize(width: 432, height: 282)
    private(set) var decision: CloseBehavior?
    private(set) var remember = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { finish(nil) }
    override func performClose(_ sender: Any?) { finish(nil) }

    init(model: Monitor) {
        let rect = NSRect(origin: .zero, size: Self.size)
        super.init(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        title = "关闭主窗口"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .aqua)
        animationBehavior = model.reduce ? .none : .documentWindow
        let host = NSHostingView(rootView: CloseChoices(model: model) { [weak self] choice, remember in
            self?.finish(choice, remember: remember)
        })
        host.sizingOptions = []
        host.frame = rect
        host.autoresizingMask = [.width, .height]
        contentView = host
    }

    private func finish(_ choice: CloseBehavior?, remember: Bool = false) {
        guard let parent = sheetParent, decision == nil else { return }
        decision = choice
        self.remember = remember
        parent.endSheet(self, returnCode: choice == nil ? .cancel : .OK)
    }
}

struct CloseChoices: View {
    let model: Monitor
    let choose: (CloseBehavior?, Bool) -> Void
    @State private var remember = false
    @State private var hover: CloseBehavior?
    private var quitNote: String {
        let away = model.awayWatch.startedAt != nil
        let writes = model.writeTracker.startedAt != nil
        if away && writes { return "停止监测，清空本次离席和写入记录。" }
        if away { return "停止监测，清空本次离席记录。" }
        if writes { return "停止监测，清空本次写入追踪结果。" }
        if model.start != nil { return "结束并保存性能记录，停止监测。" }
        if model.fans.isActive { return "停止监测，风扇将请求恢复自动调速。" }
        return "停止监测，移除菜单栏图标。"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                PulseMark().frame(width: 23, height: 23)
                Text("关闭 Undula").font(.system(size: 19, weight: .bold))
                Spacer()
                Button { choose(nil, false) } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        .frame(width: 27, height: 27).background(Color.canvasBase, in: .circle)
                }
                .accessibilityLabel("取消").help("取消  Esc").keyboardShortcut(.cancelAction)
            }
            .padding(.bottom, 17)
            row(.background, symbol: "menubar.rectangle", note: "继续监测，点菜单栏图标可打开主窗口。")
            Spacer().frame(height: 9)
            row(.quit, symbol: "power", note: quitNote)
            Spacer().frame(height: 14)
            HStack {
                Toggle("记住我的选择", isOn: $remember)
                    .toggleStyle(UndulaSwitch(showLabel: true)).font(.system(size: 13, weight: .medium))
                Spacer()
                Text("可在设置中更改").font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
        }
        .buttonStyle(SoftPress()).foregroundStyle(Color.onSurface).lineLimit(1)
        .padding(.horizontal, 23)
        .frame(width: ClosePanel.size.width, height: ClosePanel.size.height)
        .background(Color.cardBase, in: .rect(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.black.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false) }
        .environment(\.colorScheme, .light)
    }

    private func row(_ choice: CloseBehavior, symbol: String, note: String) -> some View {
        let active = hover == choice
        return Button { choose(choice, remember) } label: {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(choice == .background ? Color.sunny : Color.cardBase, in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.title).font(.system(size: 15, weight: .bold))
                    Text(note).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                }.fixedSize()
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.subtle).offset(x: active && !model.reduce ? 2 : 0)
            }
            .padding(.horizontal, 13).frame(height: 69)
            .background(Color.canvasBase, in: .rect(cornerRadius: 17))
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Color.onSurface.opacity(active ? 0.16 : 0), lineWidth: 1) }
        }
        .onHover { over in
            if over { hover = choice } else if hover == choice { hover = nil }
        }
        .animation(model.reduce ? nil : .easeOut(duration: 0.14), value: active)
        .accessibilityLabel(choice.title).accessibilityHint(note)
    }
}
