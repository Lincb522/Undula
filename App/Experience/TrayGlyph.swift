import AppKit
import SwiftUI

enum TrayStyle: String, CaseIterable, Identifiable, Sendable {
    case beat, rings, trend, logo
    var id: Self { self }
    var title: String {
        switch self {
        case .beat: "律动"
        case .rings: "双环"
        case .trend: "走势"
        case .logo: "标志"
        }
    }
    var explanation: String {
        switch self {
        case .beat: "从左到右显示最近三次 CPU 占用，越高越忙。"
        case .rings: "外环显示 CPU 占用，内环显示内存占用。"
        case .trend: "显示最近 12 次 CPU 采样，圆点标出最新读数。"
        case .logo: "固定显示 Undula 标志，图标本身无需采样。"
        }
    }
    var live: Bool { self != .logo }
}

/// Quantize to the actual size of a menu extra before comparing. No per-frame animation,
/// SwiftUI renderer or private timer is needed for the system menu bar.
struct TrayGlyph: Equatable, Sendable {
    let style: TrayStyle
    let levels: [Int?]
    static let size = CGSize(width: 20, height: 18)

    init(_ style: TrayStyle, history: [MachineSample]) {
        self.style = style
        func step(_ percent: Double?, _ count: Int) -> Int? {
            guard let p = percent, p.isFinite else { return nil }
            return Int((min(100, max(0, p)) * Double(count) / 100).rounded())
        }
        if style == .logo {
            levels = []
        } else if style == .rings {
            let last = history.last
            let ram = last.flatMap { s in s.totalGB > 0 ? s.memoryGB.map { 100 * $0 / s.totalGB } : nil }
            levels = [step(last?.cpu, 40), step(ram, 24)]
        } else {
            let count = style == .beat ? 3 : 12
            var points: [Int?] = []
            var previous: Date?
            for row in history.suffix(count) {
                if row.beginsSampling || previous.map({ row.date.timeIntervalSince($0) > 7.5 }) == true {
                    points.removeAll(keepingCapacity: true)
                }
                points.append(step(row.cpu, style == .beat ? 16 : 100))
                previous = row.date
            }
            if style == .trend {
                // Reserve two points for the final dot. Use the recent peak, with a floor to
                // avoid magnifying near-idle fluctuations into large spikes.
                let ceiling = Double(max(28, points.compactMap { $0 }.max() ?? 0))
                points = points.map { reading in reading.map { Int((24 * Double($0) / ceiling).rounded()) } }
            }
            levels = Array(repeating: nil, count: count - points.count) + points
        }
    }

    func image() -> NSImage {
        let image = NSImage(size: Self.size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            switch style {
            case .beat, .logo:
                ctx.rotate(by: -.pi / 10)
                let useLogo = style == .logo || levels.allSatisfy { $0 == nil }
                for i in 0..<3 {
                    let h: CGFloat
                    if useLogo {
                        h = [8.0, 15.5, 10.5][i]
                    } else {
                        h = (i == 1 ? 8.5 : 5.2) + CGFloat(levels[i] ?? 0) * 0.48
                        ctx.setAlpha(levels[i] == nil ? 0.32 : 1)
                    }
                    let bar = CGRect(x: CGFloat(i - 1) * 5.55 - 2, y: -h / 2, width: 4, height: h)
                    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 2, cornerHeight: 2, transform: nil))
                    ctx.fillPath()
                }
            case .rings:
                for i in 0..<2 {
                    let radius: CGFloat = i == 0 ? 7.46 : 4.02
                    ctx.setLineWidth(2.08)
                    ctx.setAlpha(0.26)
                    ctx.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
                    guard let level = levels[i], level > 0 else { continue }
                    let sweep = CGFloat(level) * .pi * 2 / (i == 0 ? 40 : 24)
                    ctx.setAlpha(1)
                    ctx.addArc(center: .zero, radius: radius, startAngle: .pi / 2,
                               endAngle: .pi / 2 - sweep, clockwise: true)
                    ctx.strokePath()
                }
            case .trend:
                ctx.setLineWidth(1.7)
                var previous: CGPoint?
                for (i, level) in levels.enumerated() {
                    guard let level else {
                        previous = nil
                        ctx.setAlpha(0.27)
                        ctx.fillEllipse(in: CGRect(x: -9.1 + CGFloat(i) * 1.5, y: -6, width: 1, height: 1))
                        continue
                    }
                    ctx.setAlpha(1)
                    let p = CGPoint(x: -8.5 + CGFloat(i) * 1.5, y: -5.5 + CGFloat(level) * 0.52)
                    if let previous {
                        ctx.move(to: previous)
                        ctx.addLine(to: p)
                        ctx.strokePath()
                    } else {
                        ctx.fillEllipse(in: CGRect(x: p.x - 0.8, y: p.y - 0.8, width: 1.6, height: 1.6))
                    }
                    if i == levels.count - 1 {
                        ctx.fillEllipse(in: CGRect(x: p.x - 1.85, y: p.y - 1.85, width: 3.7, height: 3.7))
                    }
                    previous = p
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppBrand.name
        return image
    }
}

struct TrayStylePicker: View {
    let model: Monitor
    let selection: TrayStyle
    var body: some View {
        HStack(spacing: 9) {
            ForEach(TrayStyle.allCases) { choice in
                let selected = selection == choice
                Button {
                    model.readouts.style = choice
                } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: TrayGlyph(choice, history: model.history).image())
                            .renderingMode(.template).frame(width: 24)
                        Text(choice.title).font(.system(size: 13, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 43)
                    .foregroundStyle(selected ? Color.white : Color.onSurface)
                    .background(selected ? Color.onSurface : Color.canvasBase, in: .rect(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        if selected { Circle().fill(Color.sunny).frame(width: 6, height: 6).padding(7) }
                    }
                }
                .buttonStyle(SoftPress()).help(choice.explanation)
                .accessibilityLabel(choice.title).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
