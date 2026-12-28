import AppKit
import SwiftUI

// Desktop colours are provided by the compositor. No screen sampling.
final class PassiveMaterial: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
struct Behind: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = PassiveMaterial()
        v.blendingMode = .behindWindow
        v.material = .hudWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct GlassShell<S: InsettableShape>: ViewModifier {
    let shape: S
    var anchored: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduce
    func body(content: Content) -> some View {
        content.background {
            if reduce {
                shape.fill(.black.opacity(0.93))
            } else {
                Behind().opacity(anchored ? 0.82 : 0.72).clipShape(shape)
                    .overlay(shape.fill(.black.opacity(anchored ? 0.29 : 0.21)))
                    .glassEffect(.clear, in: shape)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.65), location: 0),
                        .init(color: .white.opacity(0.15), location: 0.24),
                        .init(color: .white.opacity(0.36), location: 0.47),
                        .init(color: .white.opacity(0.08), location: 0.79),
                        .init(color: .white.opacity(0.38), location: 1),
                    ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
extension View {
    func shell<S: InsettableShape>(in shape: S, anchored: Bool = false) -> some View {
        self.modifier(GlassShell(shape: shape, anchored: anchored))
    }
    @ViewBuilder func liquidControl<S: InsettableShape>(_ shape: S) -> some View {
        self.glassEffect(.clear.interactive(), in: shape)
    }
}

struct SoftPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduce ? 0.97 : 1)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed).contentShape(Rectangle())
    }
}
struct WindowControls: NSViewRepresentable {
    var zoom: (() -> Void)?
    final class ZoomTarget: NSObject {
        var zoom: (() -> Void)?
        @objc func closeOwner(_ sender: NSButton) { sender.window?.performClose(sender) }
        @objc func toggle(_ sender: Any) { zoom?() }
    }
    func makeCoordinator() -> ZoomTarget { ZoomTarget() }
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .init(x: 0, y: 0, width: 62, height: 18))
        let actions = [
            #selector(NSWindow.performClose(_:)), #selector(NSWindow.miniaturize(_:)), #selector(NSWindow.zoom(_:)),
        ]
        for (i, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            let button = NSWindow.standardWindowButton(type, for: [.titled, .closable, .miniaturizable])!
            button.setFrameOrigin(.init(x: CGFloat(i * 22), y: (18 - button.frame.height) / 2))
            button.target = nil
            button.action = actions[i]
            if i == 0 {
                button.target = context.coordinator
                button.action = #selector(ZoomTarget.closeOwner(_:))
            }
            if i == 2 {
                button.target = context.coordinator
                button.action = #selector(ZoomTarget.toggle(_:))
                button.isEnabled = zoom != nil
            }
            view.addSubview(button)
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.zoom = zoom
        guard let control = view.subviews.last as? NSButton else { return }
        control.isEnabled = zoom != nil
        control.toolTip = zoom == nil ? nil : "展开或收起窗口  ⇧⌘F"
    }
}

struct WorkspaceWindowButton: View {
    let title: String
    let hint: String
    let wide: Bool
    let expand: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 7) {
                Image(
                    systemName: wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
                .font(.system(size: 12, weight: .bold)).frame(width: 16)
                .scaleEffect(!reduce && hovered ? (wide ? 0.87 : 1.16) : 1)
                .contentTransition(.symbolEffect(.replace))
                Text((wide ? "收起" : "展开") + title)
            }
            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
            .padding(.horizontal, 13).frame(height: 33)
            .foregroundStyle(Color.cardBase)
            .background(Color.onSurface.opacity(hovered ? 0.86 : 1), in: RoundedRectangle(cornerRadius: 10))
            .animation(reduce ? nil : .snappy(duration: 0.18), value: hovered)
        }
        .buttonStyle(SoftPress()).onHover { hovered = $0 }
        .help(wide ? "收起" + title + "  Esc" : hint + "  ⇧⌘F")
        .keyboardShortcut(wide ? .cancelAction : nil)
    }
}

struct WindowGrip: NSViewRepresentable {
    class DragBar: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragBar { DragBar() }
    func updateNSView(_ view: DragBar, context: Context) {}
}
