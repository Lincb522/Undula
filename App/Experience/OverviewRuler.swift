import SwiftUI

/// Hold a bounded slice while the sampler continues appending. The cursor only visits
/// measured instants, including when its pointer crosses a sleep or sampling gap.
@MainActor @Observable final class OverviewCursor {
    private(set) var clip: ReviewClip?
    private var index = 0
    var sample: MachineSample? { clip.map { $0.samples[index] } }
    var fraction: Double? { sample.flatMap { clip?.fraction($0.date) } }

    func move(_ fraction: Double, history: [MachineSample], seconds: Int) {
        if clip == nil, let last = history.last {
            clip = ReviewClip(history: history, from: last.date.addingTimeInterval(-Double(seconds)),
                              to: last.date, title: "概览")
        }
        if let clip { index = clip.closest(fraction) }
    }
    func release() {
        index = 0
        clip = nil
    }
}

struct OverviewRuler: View {
    let model: Monitor
    @State private var hovering: Double?
    @GestureState private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.controlActiveState) private var activeState
    private var cursor: OverviewCursor { model.overviewCursor }
    private var available: Bool {
        guard let latest = model.latest, let previous = model.history.dropLast().last else { return false }
        return latest.date.timeIntervalSince(previous.date) <= Double(model.span)
    }
    var body: some View {
        let engaged = cursor.clip != nil
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack {
                Capsule().fill(engaged ? Color.onSurface : Color.white.opacity(hovering == nil ? 0 : 1))
                let n = max(8, Int(width / 5.5))
                let center = cursor.fraction ?? hovering
                ForEach(0...n, id: \.self) { i in
                    tick(i, of: n, center: center, engaged: engaged)
                        .position(x: 9 + (width - 18) * CGFloat(i) / CGFloat(n), y: 15)
                }
            }
            .animation(reduce ? nil : .smooth(duration: 0.13), value: hovering)
            .animation(reduce ? nil : .snappy(duration: 0.21), value: engaged)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase, available { hovering = fraction(p.x, width) }
                else { hovering = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true }
                .onChanged { drag in
                    guard available || engaged else { return }
                    cursor.move(fraction(drag.location.x, width), history: model.history, seconds: model.span)
                }
                .onEnded { _ in cursor.release() })
        }
        .frame(minWidth: 66, maxWidth: 153, minHeight: 30, maxHeight: 30)
        .opacity(available || engaged ? 1 : 0.35)
        .onChange(of: pressed) { if !pressed { cursor.release() } }
        .onChange(of: model.span) { cursor.release() }
        .onChange(of: activeState) { if activeState == .inactive { cursor.release() } }
        .onDisappear { cursor.release() }
        .help(available ? "按住并左右拖动，同步查看四项历史读数。松开返回实时。" : "等待下一次采样")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("四项同步回看")
        .accessibilityHint("按下打开负载回看")
        .accessibilityAction { model.reviewRecent() }
    }
    private func fraction(_ x: CGFloat, _ width: CGFloat) -> Double {
        min(1, max(0, (x - 9) / max(1, width - 18)))
    }
    private func tick(_ i: Int, of count: Int, center: Double?, engaged: Bool) -> some View {
        let distance = abs(Double(i) - (center ?? -1) * Double(count))
        let weight = max(0, 1 - distance / 4)
        let height = i % 5 == 0 ? 12.0 : 6.5
        let ink = engaged ? Color.white.opacity(0.7) : Color.subtle.opacity(i % 5 == 0 ? 0.76 : 0.46)
        return Capsule().fill(distance <= 0.5 ? (engaged ? Color.sunny : .onSurface) : ink)
            .frame(width: distance <= 0.5 ? 3 : 1.7, height: height + (21 - height) * weight)
    }
}
