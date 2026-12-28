import SwiftUI

/// A travelling beat leaves three strokes in place. Their final geometry matches PulseMark.
struct LaunchFrame: View {
    static let duration = 1.32
    let time: Double
    private func progress(_ start: Double, _ end: Double) -> Double {
        let x = max(0, min(1, (time - start) / (end - start)))
        return x * x * (3 - 2 * x)
    }
    var body: some View {
        Canvas { context, size in
            let mid = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let settle = progress(0.41, 0.74)
            let travel = progress(0.91, 1.29)
            let reveal = progress(0.95, 1.32)
            let scale = 3.12 - 2.12 * travel
            let x = mid.x + (116.5 - mid.x) * travel - 34.5 * scale * settle * (1 - travel)
            let y = mid.y + (37.5 - mid.y) * travel - sin(travel * .pi) * 29
            let bounds = CGRect(origin: .zero, size: size)
            // A round corner of the opening follows the same arc as the mark.
            var cover = Path(bounds)
            if reveal > 0 {
                let radius = hypot(size.width, size.height) * 1.08 * reveal
                cover.addEllipse(in: CGRect(x: size.width - radius, y: size.height - radius,
                                            width: radius * 2, height: radius * 2))
            }
            context.drawLayer { layer in
                layer.clip(to: Path(bounds))
                layer.fill(cover, with: .color(.canvasBase), style: FillStyle(eoFill: true))
                if travel > 0 && travel < 1 {
                    let r = min(100, size.height * 0.17) * (1 - travel)
                    let tag = CGRect(x: x - 13 * scale - r, y: y - 13 * scale - r,
                                     width: 91 * scale + 2 * r, height: 26 * scale + 2 * r)
                    layer.fill(Path(roundedRect: tag, cornerRadius: tag.height / 2), with: .color(.canvasBase))
                }
            }
            context.translateBy(x: x, y: y)
            context.scaleBy(x: scale, y: scale)
            if settle > 0 {
                context.drawLayer { layer in
                    let name = Text(verbatim: AppBrand.name)
                        .font(.system(size: 17.5, weight: .heavy)).tracking(-0.5)
                        .foregroundStyle(Color.onSurface)
                    layer.clip(to: Path(CGRect(x: 15, y: -15, width: 78, height: 30)))
                    layer.draw(name, at: CGPoint(x: 17.5 - (1 - settle) * 62, y: 0), anchor: .leading)
                }
            }
            let turn = progress(0.32, 0.61) * 21 - progress(0.61, 0.8) * 3
            context.rotate(by: .degrees(turn))
            context.scaleBy(x: 25 / 34.0, y: 25 / 34.0)
            let sweep = progress(-0.065, 0.438) * 23 - 19
            for index in -18...18 {
                let i = Double(index)
                let center = abs(index) <= 1
                let fade = center ? 1 : 1 - progress(0.25 - abs(i) * 0.005, 0.50 - abs(i) * 0.005)
                guard fade > 0 else { continue }
                let arrival = progress(-0.065 + (i + 18) * 0.005, 0.16 + (i + 18) * 0.004)
                let pulse = exp(-pow((i - sweep) / 5.1, 2))
                let ringing = cos((i - sweep) * 0.73)
                let weight = progress(0.2 + i * 0.024, 0.52 + i * 0.024)
                let base = [14.0, 27.0, 19.0][min(2, max(0, index + 1))]
                let width = center ? 2.0 + 4.9 * weight : 2.0 * fade
                let height = max(width, (4.0 + (25 + 15 * ringing) * pulse) * (center ? 1 - weight : fade)
                    + (center ? base * weight : 0))
                let px = i * (4.35 + 4.65 * (center ? weight : settle))
                let py = -sin((i - sweep) * 0.56) * pulse * 8.0 * (1 - settle)
                let rect = CGRect(x: px - width / 2, y: py - height / 2, width: width, height: height)
                let stroke = Path(roundedRect: rect, cornerRadius: width / 2)
                context.opacity = arrival * fade
                context.fill(stroke, with: .color(.onSurface))
                context.opacity = arrival * fade * max(0, 1 - abs(i - sweep) / 3) * (1 - settle)
                context.fill(stroke, with: .color(.sunny))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SignaturePlayback: View {
    let model: Monitor
    @State private var start: Date?
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
            LaunchFrame(time: max(0, tick.date.timeIntervalSince(start ?? tick.date)))
        }
        .contentShape(Rectangle())
        .onTapGesture { model.signatureID = nil }
        .task {
            start = Date()
            do { try await Task.sleep(for: .seconds(LaunchFrame.duration)) } catch { return }
            model.signatureID = nil
        }
        .accessibilityHidden(true)
    }
}
