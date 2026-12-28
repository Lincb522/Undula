import SwiftUI

struct HistoryRange: View {
    @Binding var minutes: Int
    @Namespace private var group
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 2) {
            ForEach([1, 5, 15], id: \.self) { number in
                let current = minutes == number
                Button {
                    withAnimation(reduce ? nil : .snappy(duration: 0.22)) { minutes = number }
                } label: {
                    Text("\(number) 分钟").font(.system(size: 12, weight: current ? .semibold : .medium))
                        .foregroundStyle(current ? Color.onSurface : Color.subtle)
                        .frame(width: 58, height: 28)
                        .background {
                            if current {
                                RoundedRectangle(cornerRadius: 9).fill(.white)
                                    .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "time", in: group)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress()).accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .padding(3).background(Color.onSurface.opacity(0.045), in: .rect(cornerRadius: 12))
    }
}

struct HistoryPoint {
    let date: Date
    let value: Double
}

struct InkPlot: View {
    let segments: [[HistoryPoint]]
    let end: Date
    let span: TimeInterval
    let ceiling: Double
    let cursor: HistoryPoint?
    let stepped: Bool
    var compact = false
    var accent = false
    var body: some View {
        Canvas { ctx, size in
            let baseline = size.height - 7
            func position(_ point: HistoryPoint) -> CGPoint {
                let fraction = 1 - end.timeIntervalSince(point.date) / max(0.001, span)
                return .init(
                    x: 6 + fraction * max(0, size.width - 12),
                    y: 7 + (1 - min(1, max(0, point.value / max(0.001, ceiling)))) * max(0, size.height - 14))
            }
            if !compact {
                for i in 0...3 {
                    var guide = Path()
                    let y = 7 + CGFloat(i) * (baseline - 7) / 3
                    guide.move(to: .init(x: 4, y: y))
                    guide.addLine(to: .init(x: size.width - 4, y: y))
                    ctx.stroke(guide, with: .color(.separatorLine), style: .init(lineWidth: 0.8, dash: [3, 4]))
                }
            }
            let color: Color = accent ? .goldLine : .onSurface
            for run in segments {
                guard let first = run.first, let last = run.last else { continue }
                var path = Path()
                var p = position(first)
                path.move(to: p)
                for sample in run.dropFirst() {
                    let q = position(sample)
                    if stepped {
                        path.addLine(to: .init(x: q.x, y: p.y))
                        path.addLine(to: q)
                    } else {
                        let dx = (q.x - p.x) * 0.4
                        path.addCurve(
                            to: q, control1: .init(x: p.x + dx, y: p.y), control2: .init(x: q.x - dx, y: q.y))
                    }
                    p = q
                }
                var area = path
                area.addLine(to: .init(x: position(last).x, y: baseline))
                area.addLine(to: .init(x: position(first).x, y: baseline))
                area.closeSubpath()
                let shade: Color = accent ? .sunny : Color(white: 0.53)
                ctx.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [shade.opacity(accent ? 0.62 : 0.23), shade.opacity(0.012)]),
                        startPoint: .zero, endPoint: .init(x: 0, y: baseline)))
                ctx.stroke(
                    path, with: .color(color),
                    style: .init(lineWidth: compact ? 2.35 : 2.5, lineCap: .round, lineJoin: .round))
            }
            if let current = cursor ?? segments.last?.last, cursor != nil || current.date == end {
                let p = position(current)
                if cursor != nil {
                    var guide = Path()
                    guide.move(to: .init(x: p.x, y: 4))
                    guide.addLine(to: .init(x: p.x, y: baseline))
                    ctx.stroke(guide, with: .color(.subtle.opacity(0.4)), lineWidth: 1)
                }
                let ring = Path(ellipseIn: .init(x: p.x - 5.2, y: p.y - 5.2, width: 10.4, height: 10.4))
                ctx.fill(ring, with: .color(.sunny))
                ctx.stroke(ring, with: .color(.onSurface), lineWidth: 2.1)
            }
        }
    }
}
