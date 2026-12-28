import AppKit
import SwiftUI

private enum QuickLayout {
    static let row: CGFloat = 40
    static let gap: CGFloat = 3
    static let inset: CGFloat = 8
    static let header: CGFloat = 54
    static let footer: CGFloat = 36

    static func height(for count: Int) -> CGFloat {
        let rows = CGFloat(max(1, min(count, 7)))
        return header + footer + 2 + inset * 2 + row * rows + gap * (rows - 1)
    }
}

/// Only takes keyboard focus, leaving the previous application's menu bar and Space intact.
@MainActor final class QuickPanel {
    private var window: QuickWindow?
    var isVisible: Bool { window?.isVisible == true }

    func present(store: ShortcutStore, perform: @escaping (QuickAction) -> Void) {
        dismiss()
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let size = CGSize(width: min(518, area.width), height: min(QuickLayout.height(for: store.ordered.count), area.height))
        let frame = CGRect(x: (area.midX - size.width / 2).rounded(),
                           y: (area.minY + (area.height - size.height) * 0.62).rounded(),
                           width: size.width, height: size.height)
        let panel = QuickWindow(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                                backing: .buffered, defer: false)
        panel.title = "Undula 快捷操作"
        panel.maxSize = size
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
        panel.appearance = NSAppearance(named: .aqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]

        let session = QuickPanelSession(store: store) { [weak self, weak panel] action in
            guard let self, let panel, window === panel else { return }
            dismiss()
            if let action { perform(action) }
        }
        panel.onDismiss = { session.finish(nil) }
        let host = NSHostingView(rootView: QuickPalette(session: session))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        window = panel
        panel.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        session.focus()
        // SwiftUI may attach the editor a run-loop turn after the key window changes.
        DispatchQueue.main.async { [weak session] in session?.focus() }
    }

    func dismiss() {
        guard let panel = window else { return }
        window = nil
        panel.onDismiss = nil
        panel.orderOut(nil)
    }
}

private final class QuickWindow: NSPanel {
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func resignKey() {
        super.resignKey()
        onDismiss?()
    }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func performClose(_ sender: Any?) { onDismiss?() }
}

/// The field editor owns composition. Only committed text changes the selected command.
@MainActor @Observable final class QuickPanelSession: NSObject, NSTextFieldDelegate {
    let store: ShortcutStore
    let finish: (QuickAction?) -> Void
    @ObservationIgnored weak var field: NSTextField?
    private(set) var query = ""
    private(set) var selection: QuickAction?
    var results: [QuickAction] { store.results(for: query) }

    init(store: ShortcutStore, finish: @escaping (QuickAction?) -> Void) {
        self.store = store
        self.finish = finish
    }

    func focus() {
        guard let field, let window = field.window, window.isKeyWindow, field.currentEditor() == nil else { return }
        window.makeFirstResponder(field)
    }

    func toggleFavorite(_ action: QuickAction) {
        selection = action
        store.toggleFavorite(action)
        focus()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        query = field.stringValue
        selection = nil
        // Collapse unused rows without moving the search field under the cursor.
        guard let window = field.window else { return }
        let height = min(window.maxSize.height, QuickLayout.height(for: results.count))
        guard height != window.frame.height else { return }
        var frame = window.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        window.setFrame(frame, display: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let actions = results
            guard !actions.isEmpty else { return true }
            let index = selection.flatMap { actions.firstIndex(of: $0) } ?? 0
            let direction = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            selection = actions[(index + direction + actions.count) % actions.count]
        case #selector(NSResponder.insertNewline(_:)):
            if let selected = selection ?? results.first { finish(selected) }
        case #selector(NSResponder.cancelOperation(_:)):
            finish(nil)
        default:
            return false
        }
        return true
    }
}

private struct QuickSearchField: NSViewRepresentable {
    let session: QuickPanelSession
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 17, weight: .medium)
        field.placeholderString = "搜索快捷操作"
        field.setAccessibilityLabel("搜索快捷操作")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = session
        session.field = field
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {}
}

private struct QuickPalette: View {
    let session: QuickPanelSession

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium))
                QuickSearchField(session: session).frame(maxWidth: .infinity)
                Button { session.finish(nil) } label: {
                    Text("esc").font(.value(12)).foregroundStyle(Color.subtle)
                        .frame(width: 35, height: 23).background(Color.canvasBase, in: .rect(cornerRadius: 7))
                }
                .buttonStyle(.plain).accessibilityLabel("关闭快捷操作")
            }
            .padding(.horizontal, 20).frame(height: QuickLayout.header)
            Color.separatorLine.frame(height: 1)
            QuickResults(session: session)
            Color.separatorLine.frame(height: 1)
            HStack(spacing: 7) {
                PulseMark().frame(width: 15, height: 15).foregroundStyle(Color.onSurface)
                    .frame(width: 20, height: 20).background(Color.sunny, in: .rect(cornerRadius: 6))
                Text("Undula").font(.value(12))
                Spacer()
                Text("↑ ↓  选择")
                Text("↩  执行").padding(.leading, 9)
            }
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            .padding(.horizontal, 18).frame(height: QuickLayout.footer)
        }
        .lineLimit(1)
        .foregroundStyle(Color.onSurface)
        .background(Color.cardBase, in: shape)
        .overlay { shape.strokeBorder(.black.opacity(0.1), lineWidth: 0.5).allowsHitTesting(false) }
        .environment(\.colorScheme, .light)
    }
}

private struct QuickResults: View {
    let session: QuickPanelSession

    var body: some View {
        let results = session.results
        let selected = session.selection ?? results.first
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: QuickLayout.gap) {
                    ForEach(results, id: \.self) { action in
                        QuickResultRow(action: action, selected: action == selected,
                                       favorite: session.store.isFavorite(action),
                                       shortcut: session.store.issue(for: action) == nil ? session.store.binding(for: action)?.display : nil,
                                       perform: { session.finish(action) },
                                       toggle: { session.toggleFavorite(action) })
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity)
            .onChange(of: selected) { _, action in
                if let action { scroll.scrollTo(action) }
            }
            .onChange(of: results) { _, _ in
                if let selected { scroll.scrollTo(selected) }
            }
            .overlay {
                if results.isEmpty {
                    Text("没有匹配的操作").font(.system(size: 14)).foregroundStyle(Color.subtle).fixedSize()
                }
            }
        }
        .padding(.vertical, QuickLayout.inset)
    }
}

private struct QuickResultRow: View {
    let action: QuickAction
    let selected: Bool
    let favorite: Bool
    let shortcut: String?
    let perform: () -> Void
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        let secondary = selected ? Color.white.opacity(0.7) : Color.subtle
        HStack(spacing: 0) {
            Button(action: perform) {
                HStack(spacing: 10) {
                    Image(systemName: action.symbol).font(.system(size: 15, weight: .medium))
                        .frame(width: 22).foregroundStyle(selected ? Color.sunny : Color.onSurface)
                    Text(action.title).font(.system(size: 14, weight: .semibold)).layoutPriority(1)
                    Text(action.group).font(.system(size: 11.5)).foregroundStyle(secondary)
                    Spacer(minLength: 2)
                    if let shortcut {
                        Text(shortcut).font(.value(12)).tracking(0.8)
                            .padding(.horizontal, 7).frame(height: 23)
                            .background(selected ? .white.opacity(0.14) : Color.canvasBase, in: .rect(cornerRadius: 7))
                    }
                }
                .padding(.leading, 12).frame(height: QuickLayout.row).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: toggle) {
                Image(systemName: favorite ? "star.fill" : "star").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(favorite ? (selected ? Color.sunny : Color.goldLine) : secondary)
                    .opacity(favorite || selected || hovered ? 1 : 0.35)
                    .frame(width: 40, height: QuickLayout.row).contentShape(Rectangle())
            }
            .help(favorite ? "取消收藏" : "收藏")
            .accessibilityLabel((favorite ? "取消收藏" : "收藏") + action.title)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.white : Color.onSurface)
        .background(selected ? Color.onSurface : (hovered ? Color.canvasBase : .clear), in: .rect(cornerRadius: 12))
        .onHover { hovered = $0 }
    }
}
