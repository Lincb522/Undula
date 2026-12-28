import AppKit
import SwiftUI

let ear: CGFloat = 9
struct Housing: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let r = min(radius, h * 0.55)
        var p = Path()
        p.move(to: .zero)
        p.addQuadCurve(to: .init(x: ear, y: ear), control: .init(x: ear, y: 0))
        p.addLine(to: .init(x: ear, y: h - r))
        p.addCurve(
            to: .init(x: ear + r, y: h), control1: .init(x: ear, y: h - r * 0.33),
            control2: .init(x: ear + r * 0.33, y: h))
        p.addLine(to: .init(x: w - ear - r, y: h))
        p.addCurve(
            to: .init(x: w - ear, y: h - r), control1: .init(x: w - ear - r * 0.33, y: h),
            control2: .init(x: w - ear, y: h - r * 0.33))
        p.addLine(to: .init(x: w - ear, y: ear))
        p.addQuadCurve(to: .init(x: w, y: 0), control: .init(x: w - ear, y: 0))
        p.closeSubpath()
        return p
    }
}
extension Monitor {
    var wrapped: Bool { cutoutHeight > 0 && cutoutWidth > 0 }
    var closedWidth: CGFloat { cutoutWidth + 124 + 2 * ear }
    var openedWidth: CGFloat { max(bigSize.width, cutoutWidth + 154) + 2 * ear }
    var closedHeight: CGFloat { cutoutHeight + 3 }
    var openedHeight: CGFloat { cutoutHeight + 137 }
}
struct Wings: View {
    let model: Monitor
    let open: Bool
    var body: some View {
        let m = model.panelMetric
        let outside = (open ? model.openedWidth : model.closedWidth) / 2 - model.cutoutWidth / 2 - ear
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if model.start != nil {
                    Image(systemName: "timer").font(.system(size: 11)).foregroundStyle(Color.sunny)
                    Text(model.remaining).monospacedDigit().font(.system(size: 11, weight: .medium))
                } else {
                    Image(systemName: m.symbol).font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(model.adaptiveEnabled && model.signal != nil ? Color.sunny : .white)
                    if open {
                        Text(m.short).font(.system(size: 12.5, weight: .semibold))
                    } else {
                        Spark(series: model.series(16)).frame(width: 27, height: 16)
                    }
                }
            }
            .padding(.leading, open ? 18 : 4).padding(.trailing, 4)
            .frame(width: outside, alignment: open ? .leading : .center)
            Color.clear.frame(width: model.cutoutWidth, height: model.cutoutHeight)
            if open {
                HStack(spacing: 3) {
                    RoundAction(symbol: "pip", tip: "切换为悬浮窗") { model.action(.detach) }
                    RoundAction(symbol: "chevron.up", tip: "收起") { model.action(.collapse) }
                }
                .padding(.trailing, 15).frame(width: outside, alignment: .trailing)
            } else {
                Text(m.panelValue(model.current(m)))
                    .font(.value(m.rate || m == .ram || m == .disk ? 11 : 13))
                    .monospacedDigit()
                    .foregroundStyle(model.adaptiveEnabled && model.signal != nil ? Color.sunny : .white)
                    .padding(.leading, 2).padding(.trailing, 3).frame(width: outside)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.91).foregroundStyle(.white)
        .frame(height: model.cutoutHeight)
    }
}
struct WrappedPanel: View {
    let model: Monitor
    let open: Bool
    var body: some View {
        let w = open ? model.openedWidth : model.closedWidth
        let h = open ? model.openedHeight : model.closedHeight
        let shape = Housing(radius: open ? 29 : 14)
        ZStack(alignment: .top) {
            if open {
                OpenPanel(model: model, floating: false, underCamera: true)
                    .frame(width: w - 2 * ear, height: 137)
                    .foregroundStyle(.white).background(Color.black)
                    .padding(.top, model.cutoutHeight)
                    .transition(.opacity.combined(with: .scale(scale: model.reduce ? 1 : 0.97, anchor: .top)))
                Wings(model: model, open: true).frame(width: w).background(.black)
            } else {
                Button {
                    model.action(.expand)
                } label: {
                    Wings(model: model, open: false).frame(width: w, height: h, alignment: .top).background(.black)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: w, height: h, alignment: .top)
        .background(Color.black)
        .clipShape(shape).contentShape(shape).environment(\.colorScheme, .dark)
    }
}
