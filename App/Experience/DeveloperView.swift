import AppKit
import SwiftUI

/// The keycap alternates between a Z and the three strokes of Undula's mark.
/// Both use the same three paths. Only an intentional press starts the transition.
private struct DeveloperStamp: View {
    @State private var pulse = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Button {
            withAnimation(reduce ? nil : .spring(duration: 0.48, bounce: 0.12)) { pulse.toggle() }
        } label: {
            ZStack {
                let squircle = RoundedRectangle(cornerRadius: 40)
                squircle.fill(Color.onSurface.opacity(0.13)).offset(x: 9, y: 21)
                squircle.fill(Color.onSurface).offset(y: 12)
                squircle.fill(.white.opacity(0.29)).offset(y: 9)
                squircle.fill(Color.onSurface).offset(y: 7)
                squircle.fill(
                    LinearGradient(
                        colors: [.white, Color(white: 0.92)], startPoint: .topLeading, endPoint: .bottomTrailing))
                squircle.strokeBorder(.white, lineWidth: 2)
                StampFace(blend: pulse ? 1 : 0).padding(25)
            }
            .frame(width: 155, height: 155)
            .rotationEffect(.degrees(pulse ? 7 : -11))
            .offset(y: hovering && !reduce ? -3 : 0)
            .animation(reduce ? nil : .easeOut(duration: 0.17), value: hovering)
        }
        .buttonStyle(StampPress())
        .onHover { hovering = $0 }
        .accessibilityLabel(pulse ? "切换为开发者字母 Z" : "切换为 Undula 标志")
        .help("切换标志")
    }

    private struct StampPress: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduce
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduce ? 0.97 : 1)
                .offset(y: configuration.isPressed && !reduce ? 5 : 0)
                .opacity(configuration.isPressed ? 0.9 : 1)
                .animation(reduce ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    @Animatable struct StampFace: View {
        var blend: Double
        var body: some View {
            Canvas { context, size in
                context.scaleBy(x: size.width / 100, y: size.height / 100)
                context.translateBy(x: 50, y: 50)
                context.rotate(by: .degrees(18 * blend))
                func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * blend }
                for i in -1...1 {
                    let index = Double(i)
                    let halfHeight = [20.5, 40.0, 28.0][i + 1]
                    let top = i == 0 ? CGPoint(x: 32, y: -31) : CGPoint(x: -32, y: 31 * index)
                    let bottom = i == 0 ? CGPoint(x: -32, y: 31) : CGPoint(x: 32, y: 31 * index)
                    var path = Path()
                    path.move(to: CGPoint(x: mix(top.x, 26.5 * index), y: mix(top.y, -halfHeight)))
                    path.addLine(to: CGPoint(x: mix(bottom.x, 26.5 * index), y: mix(bottom.y, halfHeight)))
                    context.stroke(path, with: .color(.onSurface), style: .init(lineWidth: 20, lineCap: .round))
                }
            }
        }
    }
}

struct DeveloperView: View {
    @State private var copied = false
    @State private var copyFailed = false
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    private let developer = "ZIJIU522"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("开发者").font(.system(size: 21, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                HStack(spacing: 6) {
                    PulseMark().frame(width: 21, height: 21)
                    Text(verbatim: AppBrand.name).font(.system(size: 16, weight: .heavy)).tracking(-0.45)
                }
            }
            Spacer()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 13) {
                    Text(verbatim: developer).font(.system(size: 58, weight: .black, design: .rounded))
                        .tracking(-1.25).fixedSize().textSelection(.enabled)
                    HStack(spacing: 7) {
                        Image(systemName: "laptopcomputer").font(.system(size: 16, weight: .semibold))
                        Text(verbatim: AppBrand.name + "  /  macOS")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                Spacer(minLength: 16)
                DeveloperStamp().padding(.bottom, 14)
            }
            .padding(.leading, 32).padding(.trailing, 46)
            .frame(height: 238)
            .background(Color.sunny, in: .rect(cornerRadius: 24))
            Spacer()
            HStack(spacing: 15) {
                versionItem("应用版本", version)
                Rectangle().fill(Color.separatorLine).frame(width: 1, height: 36)
                versionItem("构建号", build)
                Spacer()
                Button {
                    copyVersion()
                } label: {
                    Label(
                        copied ? "已复制" : copyFailed ? "复制失败，重试" : "复制版本信息",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize().frame(minWidth: 143, minHeight: 36)
                    .background(copied ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(SoftPress()).disabled(version == nil && build == nil)
                .help("复制应用名、开发者、版本与构建号")
            }
            .padding(.horizontal, 5).padding(.bottom, 7)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.8)) } catch { return }
            copied = false
        }
    }

    private func versionItem(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
            SingleLineText(value ?? "—").font(.value(19)).textSelection(.enabled)
        }
        .frame(minWidth: 95, alignment: .leading)
    }

    private func copyVersion() {
        let text = [AppBrand.name, developer, version.map { "版本 " + $0 }, build.map { "构建号 " + $0 }]
            .compactMap { $0 }.joined(separator: "\n")
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(text, forType: .string)
        copyFailed = !copied
    }
}
