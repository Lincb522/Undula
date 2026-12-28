import AppKit
import SwiftUI

// Samples are spaced by their measured timestamps. Break a run on missing readings or sleep.
private struct HistoryPath: NSViewRepresentable {
    let series: Series
    var mini = false
    var strip = false
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeNSView(context: Context) -> TrendView { TrendView() }
    func updateNSView(_ v: TrendView, context: Context) {
        v.update(series, mini: mini, strip: strip, animate: !reduce && !strip && !mini)
    }
}

private final class TrendView: NSView {
    let line = CAShapeLayer(), maskArea = CAShapeLayer(), fill = CAGradientLayer()
    private var lastKey: String?
    private var current: Series?
    private var renderedSize = CGSize.zero
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.colors = [
            NSColor.white.withAlphaComponent(0.01).cgColor, NSColor.white.withAlphaComponent(0.32).cgColor,
        ]
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        fill.mask = maskArea
        layer?.addSublayer(fill)
        line.fillColor = nil
        line.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        line.lineCap = .round
        line.lineJoin = .round
        layer?.addSublayer(line)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    func update(_ series: Series, mini: Bool, strip: Bool, animate: Bool) {
        let key = "\(series.metric.id)-\(series.end.timeIntervalSince1970)-\(series.span)-\(series.entries.count)"
        guard lastKey != key else { return }
        lastKey = key
        let sameMetric = current?.metric == series.metric
        current = series
        line.lineWidth = strip ? 1.25 : mini ? 1.6 : 2.15
        fill.isHidden = strip
        drawSeries(animate: animate && sameMetric)
    }
    override func layout() {
        super.layout()
        if bounds.size != renderedSize { drawSeries(animate: false) }
    }
    private func drawSeries(animate: Bool) {
        guard let series = current, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        renderedSize = bounds.size
        line.frame = bounds
        fill.frame = bounds
        maskArea.frame = bounds
        let scale = window?.backingScaleFactor ?? 2
        line.contentsScale = scale
        maskArea.contentsScale = scale
        fill.contentsScale = scale
        let trace = CGMutablePath()
        let area = CGMutablePath()
        var previous: CGPoint?
        var first: CGPoint?
        var last: Date?
        func finish() {
            if let previous, let first {
                area.addLine(to: .init(x: previous.x, y: 0))
                area.addLine(to: .init(x: first.x, y: 0))
                area.closeSubpath()
            }
            previous = nil
            first = nil
        }
        let points = series.entries
        // Bound chart work to visible pixel density, keeping the last and extreme points.
        let step = max(1, Int(ceil(Double(points.count) / max(100, bounds.width))))
        for index in points.indices {
            let entry = points[index]
            if entry.beginsSampling || (last.map { entry.date.timeIntervalSince($0) > 7.5 } ?? false) { finish() }
            last = entry.date
            guard let v = series.metric.reading(entry), v.isFinite else {
                finish()
                continue
            }
            if step > 1, index % step != 0, index + 1 < points.count, v != series.maximum { continue }
            let point = CGPoint(
                x: bounds.width * series.fraction(entry), y: bounds.height * min(1, max(0, v / series.ceiling)))
            if let prev = previous {
                let dx = (point.x - prev.x) * 0.38
                for path in [area, trace] {
                    path.addCurve(
                        to: point, control1: .init(x: prev.x + dx, y: prev.y),
                        control2: .init(x: point.x - dx, y: point.y))
                }
            } else {
                first = point
                trace.move(to: point)
                area.move(to: point)
                trace.addLine(to: .init(x: point.x + 0.01, y: point.y))
            }
            previous = point
        }
        finish()
        for (layer, p) in [(line, trace), (maskArea, area)] {
            if animate, let old = layer.path, old.isEmpty == false, !p.isEmpty {
                // Cross-fade updates whose sample counts or discontinuities change.
                let change = CATransition()
                change.type = .fade
                change.duration = 0.18
                layer.add(change, forKey: "step")
            }
            layer.path = p
        }
    }
}

struct Spark: View {
    var series: Series
    var body: some View {
        HistoryPath(series: series, strip: true).accessibilityHidden(true)
    }
}
struct Wave: View {
    let series: Series
    var cursor: Double?
    var mini = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        let historyPoint = cursor.flatMap { series.nearest($0) }
        let selected = historyPoint ?? series.entries.last
        GeometryReader { g in
            let w = g.size.width
            let h = g.size.height
            ZStack(alignment: .topLeading) {
                if !mini {
                    ForEach(1...3, id: \.self) { i in
                        Path { p in
                            let x = w * CGFloat(i) / 4
                            p.move(to: .init(x: x, y: h * 0.1))
                            p.addLine(to: .init(x: x, y: h))
                        }
                        .stroke(.white.opacity(0.16), style: .init(lineWidth: 0.7, dash: [2, 4]))
                    }
                }
                HistoryPath(series: series, mini: mini)
                if let selected, let v = series.metric.reading(selected) {
                    let x = w * series.fraction(selected)
                    let y = h * (1 - min(1, v / series.ceiling))
                    if historyPoint != nil {
                        Path { p in
                            p.move(to: .init(x: x, y: 0))
                            p.addLine(to: .init(x: x, y: h))
                        }
                        .stroke(.white.opacity(0.4), lineWidth: 0.8)
                        Text(selected.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit().font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                            .background(.black.opacity(0.5), in: Capsule())
                            .position(x: min(w - 44, max(44, x)), y: y < 28 ? y + 24 : y - 22)
                    }
                    ZStack {
                        Circle().fill(Color.focus.opacity(0.23))
                            .frame(width: mini ? 12 : 22, height: mini ? 12 : 22)
                        Circle().fill(Color.focus).stroke(.white.opacity(0.98), lineWidth: mini ? 1.3 : 2)
                            .frame(width: mini ? 6 : 10, height: mini ? 6 : 10)
                    }
                    .position(x: x, y: y)
                    .animation(reduce || mini || cursor != nil ? nil : .easeOut(duration: 0.20), value: y)
                } else if !mini {
                    Text(series.entries.count < 2 ? "正在采样" : "暂无读数").foregroundStyle(.secondary)
                        .frame(width: w, height: h)
                }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(series.metric.title + "历史曲线")
    }
}
