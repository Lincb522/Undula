import SwiftUI

extension Color {
    static let onSurface = Color(red: 32 / 255, green: 33 / 255, blue: 36 / 255)
    static let subtle = Color(red: 108 / 255, green: 110 / 255, blue: 116 / 255)
    static let separatorLine = Color(red: 233 / 255, green: 233 / 255, blue: 235 / 255)
    static let canvasBase = Color(red: 241 / 255, green: 242 / 255, blue: 244 / 255)
    static let sunny = Color(red: 1, green: 212 / 255, blue: 56 / 255)
    static let cardBase = Color.white
    static let goldLine = Color(red: 0.96, green: 0.73, blue: 0.045)
}

extension Font {
    static func value(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded)
    }
}

struct PulseMark: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 34, y: size.height / 34)
            ctx.translateBy(x: 17, y: 17)
            ctx.rotate(by: .degrees(18))
            for (x, h) in [(-9.0, 14.0), (0.0, 27.0), (9.0, 19.0)] {
                let bar = Path(
                    roundedRect: .init(x: x - 3.45, y: -h / 2, width: 6.9, height: h), cornerRadius: 3.45)
                ctx.fill(bar, with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}

struct SurfaceStyle: ViewModifier {
    var raised: Bool = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content.background {
            shape.fill(Color.cardBase)
                .shadow(color: .black.opacity(raised ? 0.062 : 0.022), radius: raised ? 12 : 5, y: raised ? 6 : 2)
                .shadow(color: .black.opacity(0.035), radius: 0.8, y: 0.6)
        }
        .contentShape(shape)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }
    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) var reduce
        var body: some View {
            configuration.label
                .background(Color.onSurface.opacity(hover ? 0.055 : 0), in: .rect(cornerRadius: 10))
                .scaleEffect(configuration.isPressed && !reduce ? 0.955 : 1)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}
