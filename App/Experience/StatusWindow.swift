import AppKit
import SwiftUI

/// Pin to the status item's screen, including when the menu bar is on a secondary display.
enum StatusPlacement {
    static func frame(anchor: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let left = visible.minX + 8
        let right = visible.maxX - size.width - 8
        return CGRect(x: max(left, min(right, (anchor.midX - size.width / 2).rounded())),
                      y: max(visible.minY, min(anchor.minY, visible.maxY) - size.height - 5),
                      width: size.width, height: size.height)
    }
}

/// A transient panel takes key focus without taking the active application's menu bar.
/// The SwiftUI content is released on dismissal, so it cannot keep observing samples.
@MainActor final class StatusWindow: NSPanel {
    var dismissed: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func resignKey() {
        super.resignKey()
        dismiss()
    }
    override func performClose(_ sender: Any?) { dismiss() }
    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss() } else { super.keyDown(with: event) }
    }
    func dismiss() {
        guard let completion = dismissed else { return }
        dismissed = nil
        orderOut(nil)
        completion()
    }
    init(frame: CGRect, model: Monitor, perform: @escaping (StatusAction) -> Void) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = AppBrand.name + " 状态"
        isOpaque = false
        isReleasedWhenClosed = false
        isFloatingPanel = true
        acceptsMouseMovedEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = model.reduce ? .none : .utilityWindow
        appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: StatusFlyout(model: model, perform: perform).environment(\.colorScheme, .light))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        contentView = host
        setFrame(frame, display: false)
    }
}
