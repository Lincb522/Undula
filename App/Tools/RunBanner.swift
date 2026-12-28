import AppKit
import SwiftUI

/// One local, nonactivating reminder. It can be dismissed without switching away from work.
@MainActor final class RunBanner {
    private var panel: NSPanel?
    private var delay: Task<Void, Never>?

    func dismiss() {
        delay?.cancel()
        delay = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func present(_ reason: RunWatch.Finish, open: @escaping () -> Void) {
        present(name: "等它跑完", detail: reason.title, symbol: reason == .exited ? "flag.checkered" : "clock", open: open)
    }

    var visible: Bool { panel?.isVisible == true }

    func present(name: String, detail: String, symbol: String, stacked: Bool = false, open: @escaping () -> Void) {
        dismiss()
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let frame = NSRect(x: screen.maxX - 340, y: screen.maxY - (stacked ? 182 : 94), width: 322, height: 76)
        let notice = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        notice.level = .floating
        notice.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        notice.isOpaque = false
        notice.backgroundColor = .clear
        notice.hasShadow = true
        notice.hidesOnDeactivate = false
        notice.isReleasedWhenClosed = false
        let content = HStack(spacing: 12) {
            Button {
                self.dismiss()
                open()
            } label: {
                HStack(spacing: 13) {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 42, height: 42).background(Color.sunny, in: .rect(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Undula  ·  " + name).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        Text(detail).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.help("查看记录")
            Button { self.dismiss() } label: {
                Image(systemName: "xmark").fontWeight(.medium).frame(width: 28, height: 28)
                    .background(Color.canvasBase, in: .circle)
            }.accessibilityLabel("关闭提醒")
        }.foregroundStyle(Color.onSurface).buttonStyle(SoftPress()).padding(.horizontal, 16)
            .frame(width: 322, height: 76).background(Color.cardBase, in: .rect(cornerRadius: 22))
            .environment(\.colorScheme, .light)
        notice.contentView = NSHostingView(rootView: content)
        panel = notice
        notice.orderFrontRegardless()
        delay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.dismiss()
        }
    }
}
