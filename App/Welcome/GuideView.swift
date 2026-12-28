import SwiftUI

/// The first three scenes use isolated demo data. The optional access page uses real, opt-in controls.
struct GuideView: View {
    let onFinish: () -> Void
    let previewTime: Double?
    let accessModel: Monitor?
    private var lastPage: GuidePage { accessModel == nil ? .tasks : .permissions }
    private var pages: [GuidePage] { GuidePage.allCases.filter { $0.rawValue <= lastPage.rawValue } }
    @State private var page: GuidePage
    @State private var replay = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    init(
        onFinish: @escaping () -> Void, initialPage: Int = 0, previewTime: Double? = nil,
        accessModel: Monitor? = nil
    ) {
        self.onFinish = onFinish
        self.previewTime = previewTime
        self.accessModel = accessModel
        let initial = GuidePage(rawValue: initialPage) ?? .review
        _page = State(initialValue: initial == .permissions && accessModel == nil ? .tasks : initial)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                progress
                Spacer()
                VStack(alignment: .leading, spacing: 16) {
                    featureMark
                        .frame(width: 58, height: 58)
                        .background(Color.sunny, in: .rect(cornerRadius: 17))
                        .padding(.bottom, 6)
                        .accessibilityHidden(true)
                    Text(page.heading)
                        .font(.system(size: 33, weight: .bold))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Text(page.copy)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(nil).lineSpacing(7)
                        .foregroundStyle(Color.subtle)
                        .fixedSize()
                }
                .id(page)
                .transition(reduce ? .identity : .opacity.combined(with: .offset(y: 8)))
                Spacer()
                navigation
            }
            .frame(width: 282, alignment: .leading)
            .padding(.leading, 42).padding(.trailing, 36)
            .padding(.top, 33).padding(.bottom, 40)
            ZStack(alignment: .bottom) {
                if page == .permissions, let accessModel {
                    PermissionGuide(model: accessModel, embedded: true)
                        .padding(19)
                        .frame(width: 466, height: 412)
                        .background(.white, in: .rect(cornerRadius: 17))
                        .padding(14)
                        .transition(reduce ? .identity : .opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    GuideStage(page: page, previewTime: previewTime).id(replay)
                        .transition(reduce ? .identity : .opacity.combined(with: .scale(scale: 0.96)))
                    HStack(spacing: 8) {
                        if let shortcut = page.shortcut {
                            Text(shortcut.action)
                                .font(.system(size: 13, weight: .medium))
                            Text(shortcut.keys)
                                .font(.system(size: 13, weight: .semibold))
                                .tracking(1.3).padding(.leading, 1.3)
                                .padding(.horizontal, 7).frame(height: 23)
                                .background(Color.white, in: .rect(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.separatorLine))
                        }
                        if !reduce {
                            Button {
                                replay += 1
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(QuietButton())
                            .help("重播演示").accessibilityLabel("重播演示")
                        }
                    }
                    .fixedSize()
                    .foregroundStyle(Color.subtle)
                    .frame(height: 32).padding(.bottom, 17)
                }
            }
            .frame(width: 494, height: 440)
            .background(Color.canvasBase.opacity(0.82))
            .clipShape(.rect(cornerRadius: 19))
            .padding(.trailing, 14)
        }
        .frame(width: 868, height: 468)
        .foregroundStyle(Color.onSurface)
        .modifier(SurfaceStyle())
        .environment(\.colorScheme, .light)
        .transaction { if reduce { $0.disablesAnimations = true } }
    }

    @ViewBuilder
    private var featureMark: some View {
        switch page {
        case .review: PulseMark().frame(width: 42, height: 42)
        case .notch: Image(systemName: "macwindow.on.rectangle").font(.system(size: 27, weight: .semibold))
        case .tasks: Image(systemName: "list.bullet.indent").font(.system(size: 26, weight: .bold))
        case .permissions: Image(systemName: "lock.open").font(.system(size: 26, weight: .semibold))
        }
    }

    private var progress: some View {
        HStack(spacing: 4) {
            ForEach(pages, id: \.self) { item in
                Button {
                    go(to: item)
                } label: {
                    Capsule().fill(item == page ? Color.sunny : Color.separatorLine)
                        .frame(width: item == page ? 38 : 18, height: 6)
                        .frame(height: 28)
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(item == page ? .isSelected : [])
                .help(item.name)
            }
        }
    }

    private var navigation: some View {
        HStack(spacing: 12) {
            if let previous = GuidePage(rawValue: page.rawValue - 1) {
                Button {
                    go(to: previous)
                } label: {
                    Image(systemName: "arrow.left").frame(width: 44, height: 44)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 15))
                }
                .help("上一步").accessibilityLabel("上一步")
            }
            Button {
                if page != lastPage, let next = GuidePage(rawValue: page.rawValue + 1) {
                    go(to: next)
                } else {
                    onFinish()
                }
            } label: {
                HStack(spacing: 14) {
                    Text(page == lastPage ? (accessModel?.replayingGuide == true ? "完成" : "开始使用") : "下一步")
                    Image(systemName: page == lastPage ? "checkmark" : "arrow.right")
                }
                .foregroundStyle(.white)
                .frame(width: 128, height: 44)
                .background(Color.onSurface, in: .rect(cornerRadius: 15))
            }
            .keyboardShortcut(.defaultAction)
            if page != lastPage {
                Button("跳过", action: onFinish)
                    .foregroundStyle(Color.subtle).padding(.horizontal, 12)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .fixedSize()
        .buttonStyle(SoftPress())
    }

    private func go(to page: GuidePage) {
        guard self.page != page else { return }
        withAnimation(reduce ? nil : .smooth(duration: 0.32)) {
            self.page = page
            replay += 1
        }
    }
}

private enum GuidePage: Int, CaseIterable {
    case review, notch, tasks, permissions

    var name: String {
        switch self {
        case .review: "负载回看"
        case .notch: "刘海与悬浮窗"
        case .tasks: "任务管理"
        case .permissions: "权限与访问"
        }
    }

    var shortcut: (action: String, keys: String)? {
        switch self {
        case .review: ("打开回看", "⌘J")
        case .notch: ("显示或隐藏悬浮窗", "⌘3")
        case .tasks: ("展开任务窗口", "⇧⌘F")
        case .permissions: nil
        }
    }

    var heading: String {
        switch self {
        case .review: "欢迎使用 Undula"
        case .notch: "悬浮窗"
        case .tasks: "进程分组"
        case .permissions: "权限与访问"
        }
    }

    var copy: String {
        switch self {
        case .review: "最近 15 分钟的负载可以直接回看，\n不用先点「开始记录」。"
        case .notch: "按住刘海面板底部的横条往下拉，\n用完再拖回屏幕顶部中央。"
        case .tasks: "点开 Xcode 旁的箭头，\n可以看到编译器占了多少内存。"
        case .permissions: "看 CPU、内存、网速和电量不用授权。\n其他功能可以用到时再设。"
        }
    }
}

/// Finite timeline. Every frame, including the pointer, is computed from a single clock.
/// Local interactions override the animation immediately. No repeating timer is kept alive.
private struct GuideStage: View {
    let page: GuidePage
    let previewTime: Double?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var start: Date?
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduce || finished || previewTime != nil)) {
            tick in
            let time =
                reduce ? 4 : previewTime ?? (finished ? 4 : max(0, tick.date.timeIntervalSince(start ?? tick.date)))
            switch page {
            case .review: ReplayDemo(time: time)
            case .notch: NotchDemo(time: time)
            case .tasks: ProcessDemo(time: time)
            case .permissions: EmptyView()
            }
        }
        .lineLimit(1)
        .frame(width: 494, height: 380).padding(.bottom, 60)
        .task(id: !reduce && previewTime == nil) {
            guard !reduce, previewTime == nil else { return }
            finished = false
            start = Date()
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            finished = true
        }
    }
}

extension Double {
    fileprivate func progress(from start: Double, to end: Double) -> Double {
        let p = min(max((self - start) / (end - start), 0), 1)
        return p * p * (3 - 2 * p)
    }
}

private struct DemoCard: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 22)
                .fill(.white)
                .shadow(color: .black.opacity(0.095), radius: 16, y: 10)
                .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
        }
    }
}

private struct DemoPointer: View {
    let x: Double
    let y: Double
    let press: Double
    let opacity: Double

    var body: some View {
        ZStack {
            Circle().fill(Color.sunny.opacity(0.35)).frame(width: 43, height: 43)
                .scaleEffect(0.35 + press * 0.65).opacity(press)
            Image(systemName: "cursorarrow")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.black)
                .background {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 24, weight: .black))
                        .foregroundStyle(.white)
                        .scaleEffect(1.13)
                }
                .shadow(color: .black.opacity(0.22), radius: 2, y: 2)
                .scaleEffect(1 - 0.16 * press, anchor: .topLeading)
                .offset(x: 9, y: 12)
        }
        .position(x: x, y: y)
        .opacity(opacity)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - Scrub four tracks with one cursor

private struct DemoSeries {
    let name: String
    let unit: String
    let values: [Double]
    let range: ClosedRange<Double>
    let decimals: Int

    func read(_ fraction: Double) -> Double {
        let index = min(1, max(0, fraction)) * Double(values.count - 1)
        let left = min(Int(index), values.count - 2)
        let t = index.progress(from: Double(left), to: Double(left + 1))
        return values[left] + t * (values[left + 1] - values[left])
    }

    static let example: [DemoSeries] = [
        .init(
            name: "CPU", unit: "%",
            values: [14, 18, 36, 29, 24, 26, 19, 15, 16, 26, 60, 91, 73, 27, 21, 30, 20, 17, 23],
            range: 0...100, decimals: 0),
        .init(
            name: "内存", unit: "GB",
            values: [
                12, 11.9, 12.3, 12.6, 12.9, 12.7, 12.6, 13, 13.4, 13.4, 14, 15.4, 15.2, 15.1, 14.3, 14.6, 14.5, 14,
                14.1,
            ],
            range: 10.5...17, decimals: 1),
        .init(
            name: "下载", unit: "MB/s",
            values: [
                0.3, 2.8, 1.5, 1.8, 0.4, 0.4, 2.1, 3.8, 2.2, 4.9, 3.6, 0.8, 0.5, 0.6, 1.2, 2.4, 0.6, 1.1, 0.3,
            ],
            range: 0...5.5, decimals: 1),
        .init(
            name: "功率", unit: "W",
            values: [9, 11, 17, 14, 12, 12, 8, 9, 14, 16, 24, 35, 32, 22, 11, 18, 15, 13, 14],
            range: 0...40, decimals: 1),
    ]
}

private struct DemoWave: View {
    let series: DemoSeries
    let position: Double
    let reveal: Double
    let highlighted: Bool

    var body: some View {
        Canvas { ctx, size in
            func point(_ t: Double) -> CGPoint {
                let ratio =
                    (series.read(t) - series.range.lowerBound) / (series.range.upperBound - series.range.lowerBound)
                return CGPoint(x: 6 + t * (size.width - 12), y: 6 + (size.height - 12) * (1 - ratio))
            }
            let color: Color = highlighted ? .goldLine : .onSurface
            let ink: Color = highlighted ? .sunny : .onSurface
            var curve = Path()
            curve.move(to: point(0))
            for index in 1...144 {
                curve.addLine(to: point(Double(index) / 144))
            }
            var fill = curve
            fill.addLine(to: .init(x: size.width - 6, y: size.height))
            fill.addLine(to: .init(x: 6, y: size.height))
            fill.closeSubpath()
            ctx.clip(to: Path(CGRect(x: -7, y: -7, width: (size.width + 14) * reveal, height: size.height + 14)))
            ctx.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [ink.opacity(highlighted ? 0.58 : 0.18), .clear]),
                    startPoint: .zero, endPoint: .init(x: 0, y: size.height)))
            ctx.stroke(curve, with: .color(color), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let center = point(position)
            let dot = Path(ellipseIn: .init(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
            ctx.fill(dot, with: .color(.sunny))
            ctx.stroke(dot, with: .color(.onSurface), lineWidth: 2)
        }
    }
}

private struct ReplayDemo: View {
    let time: Double
    @State private var selected: Double?
    private let width = 252.0
    private var position: Double {
        selected ?? 0.94 - 0.76 * time.progress(from: 0.92, to: 2.12) + (11.0 / 18 - 0.18)
            * time.progress(from: 2.28, to: 3.12)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: "gobackward")
                Text("负载回看")
                Spacer()
                Text("示例").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                let seconds = Int((position * 900).rounded())
                Text(String(format: "09:%02d:%02d", 30 + seconds / 60, seconds % 60))
                    .font(.value(14)).padding(.horizontal, 10).frame(height: 26)
                    .background(Color.sunny, in: Capsule())
            }
            .font(.system(size: 15, weight: .semibold))
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(DemoSeries.example, id: \.name) { series in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(series.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                            HStack(alignment: .lastTextBaseline, spacing: 3) {
                                Text(
                                    series.read(position),
                                    format: .number.precision(.fractionLength(series.decimals))
                                )
                                .font(.value(21))
                                Text(series.unit).font(.value(11)).foregroundStyle(Color.subtle)
                            }
                        }
                        .frame(width: 90, height: 56, alignment: .leading)
                    }
                }
                graph
            }
        }
        .padding(.horizontal, 23).padding(.vertical, 20)
        .frame(width: 402)
        .modifier(DemoCard())
        .offset(y: 10)
    }

    private var graph: some View {
        ZStack(alignment: .leading) {
            ForEach(0...4, id: \.self) { i in
                Rectangle().fill(Color.separatorLine).frame(width: 0.7)
                    .offset(x: width * Double(i) / 4)
            }
            ZStack {
                Rectangle().fill(Color.sunny.opacity(0.25)).frame(width: 14)
                Rectangle().fill(Color.goldLine).frame(width: 1.3)
            }
            .offset(x: width * position - 7)
            .opacity(selected == nil ? time.progress(from: 0.54, to: 0.8) : 1)
            VStack(spacing: 0) {
                ForEach(Array(DemoSeries.example.enumerated()), id: \.element.name) { index, series in
                    let delay = 0.06 * Double(index)
                    DemoWave(
                        series: series, position: position,
                        reveal: selected == nil ? time.progress(from: delay, to: 0.58 + delay) : 1,
                        highlighted: index == 0
                    )
                    .frame(width: width + 12, height: 52).frame(width: width, height: 56)
                }
            }
            if selected == nil {
                DemoPointer(
                    x: width * position + 32 * (1 - time.progress(from: 0.57, to: 0.92)),
                    y: 124 + 28 * (1 - time.progress(from: 0.57, to: 0.92)),
                    press: time.progress(from: 0.81, to: 0.99) - time.progress(from: 3.10, to: 3.34),
                    opacity: time.progress(from: 0.52, to: 0.78) - time.progress(from: 3.27, to: 3.57))
            }
        }
        .frame(width: width, height: 224)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { event in
                    selected = min(1, max(0, event.location.x / width))
                }
        )
        .accessibilityElement(children: .ignore)
        .help("在图上左右拖动")
        .accessibilityLabel("示例时间线")
        .accessibilityValue("\(Int(position * 900)) 秒")
        .accessibilityAdjustableAction { direction in
            selected = min(1, max(0, position + (direction == .increment ? 1 : -1) / 18))
        }
    }
}

// MARK: - Pull the same panel away from the camera housing

private struct NotchDemo: View {
    let time: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var userOffset: CGSize?
    @State private var dragOrigin: CGSize?

    private var opening: Double { userOffset == nil ? time.progress(from: 0.5, to: 1.03) : 1 }
    private var offset: CGSize {
        if let userOffset { return userOffset }
        let slide = time.progress(from: 1.92, to: 3.15)
        return CGSize(width: 33 * slide, height: 108 * slide + 13 * sin(slide * .pi))
    }
    private var floating: Double { Double(offset.height).progress(from: 0, to: 25) }

    var body: some View {
        ZStack(alignment: .top) {
            wallpaper
            Housing(radius: 11).fill(.black).frame(width: 119, height: 26)
            panel
            Circle().fill(Color(white: 0.12)).frame(width: 8, height: 8)
                .overlay(Circle().fill(Color(white: 0.28)).frame(width: 2, height: 2).offset(x: 1, y: -1))
                .padding(.top, 8).allowsHitTesting(false)
            if userOffset == nil {
                let arrival = time.progress(from: 0, to: 0.55)
                let grab = time.progress(from: 1.05, to: 1.76)
                DemoPointer(
                    x: 145 - 32 * arrival + 102 * grab + offset.width,
                    y: 98 - 82 * arrival + 116 * grab + offset.height,
                    press: time.progress(from: 1.67, to: 1.91) - time.progress(from: 3.08, to: 3.33),
                    opacity: time.progress(from: 0.05, to: 0.3) - time.progress(from: 3.32, to: 3.6))
            }
        }
        .frame(width: 430, height: 298)
        .clipShape(.rect(cornerRadius: 16))
        .padding(7).background(Color.onSurface, in: .rect(cornerRadius: 22))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 10)
        .offset(y: 10)
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(
                colors: [.white, .canvasBase, .separatorLine], startPoint: .topLeading, endPoint: .bottomTrailing)
            Ellipse()
                .fill(LinearGradient(colors: [.white, .separatorLine], startPoint: .topLeading, endPoint: .bottom))
                .frame(width: 655, height: 315).rotationEffect(.degrees(-28)).offset(x: 61, y: 96)
            Ellipse()
                .fill(
                    LinearGradient(
                        colors: [.sunny, .sunny.opacity(0.18)], startPoint: .leading, endPoint: .trailing)
                )
                .frame(width: 590, height: 285).rotationEffect(.degrees(23)).offset(x: -100, y: 210)
            Ellipse().fill(LinearGradient(colors: [.white, .canvasBase], startPoint: .top, endPoint: .bottom))
                .frame(width: 620, height: 262).rotationEffect(.degrees(-25)).offset(x: 175, y: 180)
        }
        .frame(width: 430, height: 298)
        .overlay(alignment: .top) {
            HStack(spacing: 9) {
                PulseMark().frame(width: 15, height: 15)
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 24)
        }
        .accessibilityHidden(true)
    }

    private var panel: some View {
        let w = 226 + 68 * opening
        let h = 28 + 117 * opening
        let corner = 22 * floating
        let shell = UnevenRoundedRectangle(
            topLeadingRadius: corner, bottomLeadingRadius: 12 + 10 * opening,
            bottomTrailingRadius: 12 + 10 * opening, topTrailingRadius: corner)
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "cpu")
                Text("CPU")
                Spacer()
                if opening < 0.5 {
                    Text("23%").font(.value(13)).foregroundStyle(Color.sunny)
                } else {
                    Image(systemName: "pip")
                    Image(systemName: floating > 0.5 ? "arrow.up.to.line" : "chevron.up")
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(height: 28).padding(.top, floating * 5)
            VStack(spacing: 0) {
                HStack(spacing: 22) {
                    Text("23%").font(.value(34))
                    DemoWave(series: DemoSeries.example[0], position: 1, reveal: opening, highlighted: true)
                        .frame(width: 157, height: 46)
                }
                .fixedSize().frame(height: 56)
                HStack(spacing: 0) {
                    metric("内存", "14.1 GB")
                    metric("下载", "0.3 MB/s")
                    metric("电量", "80%")
                    metric("功率", "14 W")
                }
                Capsule().fill(.white.opacity(0.68)).frame(width: 38, height: 4).frame(height: 24)
            }
            .opacity(opening.progress(from: 0.42, to: 1))
        }
        .foregroundStyle(.white)
        .frame(width: w - 36)
        .frame(width: w, height: h, alignment: .top)
        .background {
            shell.fill(.black.opacity(1 - 0.40 * floating))
                .glassEffect(.clear, in: shell)
                .overlay(shell.strokeBorder(.white.opacity(0.44 * floating), lineWidth: 1))
        }
        .clipShape(shell)
        .background(alignment: .top) {
            Housing(radius: 12 + 10 * opening).fill(.black).frame(width: w + 2 * ear, height: h)
                .opacity(1 - floating)
        }
        .shadow(color: .black.opacity(0.16), radius: 8, y: 6)
        .contentShape(Rectangle())
        .offset(x: offset.width, y: offset.height)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { event in
                    let origin = dragOrigin ?? offset
                    dragOrigin = origin
                    userOffset = CGSize(
                        width: min(65, max(-65, origin.width + event.translation.width)),
                        height: min(145, max(0, origin.height + event.translation.height)))
                }
                .onEnded { event in
                    let tap = abs(event.translation.width) + abs(event.translation.height) < 4
                    settle(docked: tap ? offset.height > 0 : offset.height < 43)
                    dragOrigin = nil
                }
        )
        .accessibilityElement(children: .ignore)
        .help(offset.height > 0 ? "拖回顶部" : "向下拖动")
        .accessibilityLabel(offset.height > 0 ? "示例面板，贴回刘海" : "示例面板，移到桌面")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { settle(docked: offset.height > 0) }
    }

    private func settle(docked: Bool) {
        withAnimation(reduce ? nil : .spring(duration: 0.38, bounce: 0.12)) {
            userOffset = docked ? .zero : (offset.height < 43 ? CGSize(width: 33, height: 108) : offset)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5)).opacity(0.72)
            Text(value).font(.value(12)).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Process disclosure

private struct ProcessDemo: View {
    let time: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var selected: Int?
    private var opening: Double {
        if let selected { return selected == 0 ? 0 : 1 }
        return time.progress(from: 1.22, to: 1.84)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("任务管理").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("分组示例").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
            }
            .frame(height: 29).padding(.bottom, 10)
            HStack(spacing: 0) {
                Text("进程名").padding(.leading, 10)
                Spacer()
                Text("CPU").frame(width: 72, alignment: .trailing)
                Text("内存").frame(width: 80, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
            .padding(.trailing, 12).frame(height: 29)
            Rectangle().fill(Color.separatorLine).frame(height: 1).padding(.bottom, 6)
            group(1, symbol: "hammer.fill", title: "Xcode", cpu: 27, memory: "1.6 GB")
            group(2, symbol: "safari", title: "Safari", cpu: 14, memory: "820 MB")
            HStack(spacing: 10) {
                PulseMark().frame(width: 21, height: 21)
                Text("Undula")
                Spacer()
                values(cpu: 1, memory: "63 MB")
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.leading, 35).padding(.trailing, 12).frame(height: 46)
        }
        .frame(width: 362).padding(.horizontal, 20).padding(.vertical, 19)
        .modifier(DemoCard())
        .overlay {
            if selected == nil {
                let approach = time.progress(from: 0.38, to: 1.15)
                DemoPointer(
                    x: 140 - 103 * approach, y: 195 - 78 * approach,
                    press: time.progress(from: 1.08, to: 1.24) - time.progress(from: 1.24, to: 1.53),
                    opacity: time.progress(from: 0.16, to: 0.48) - time.progress(from: 1.54, to: 1.95))
            }
        }
        .offset(y: 10)
    }

    private func group(_ id: Int, symbol: String, title: String, cpu: Int, memory: String) -> some View {
        let active = (selected ?? 1) == id
        let fraction = active ? opening : 0
        return VStack(spacing: 0) {
            Button {
                withAnimation(reduce ? nil : .smooth(duration: 0.33)) {
                    selected = fraction > 0.5 ? 0 : id
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .rotationEffect(.degrees(90 * fraction)).frame(width: 16)
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 21)
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    values(cpu: cpu, memory: memory)
                }
                .padding(.leading, 9).padding(.trailing, 12).frame(height: 46)
                .background(Color.sunny.opacity(fraction * 0.62), in: .rect(cornerRadius: 12))
            }
            .buttonStyle(SoftPress())
            .help(fraction > 0.5 ? "收起子进程" : "展开子进程")
            .accessibilityHint(fraction > 0.5 ? "收起子进程" : "展开子进程")
            VStack(spacing: 0) {
                child(
                    title: id == 1 ? "swift-frontend" : "WebContent", cpu: id == 1 ? 84 : 13,
                    memory: id == 1 ? "705 MB" : "315 MB", first: true)
                child(
                    title: id == 1 ? "sourcekit-lsp" : "Networking", cpu: id == 1 ? 16 : 2,
                    memory: id == 1 ? "284 MB" : "82 MB", first: false)
            }
            .frame(height: 76 * fraction, alignment: .top).clipped()
            .accessibilityHidden(fraction < 0.5)
        }
    }

    private func child(title: String, cpu: Int, memory: String, first: Bool) -> some View {
        let fraction = selected != nil ? 1 : time.progress(from: first ? 1.38 : 1.56, to: first ? 1.95 : 2.26)
        return HStack(spacing: 10) {
            Path { path in
                path.move(to: .init(x: 0, y: 0))
                path.addLine(to: .init(x: 0, y: 11))
                path.addQuadCurve(to: .init(x: 8, y: 19), control: .init(x: 0, y: 19))
                path.addLine(to: .init(x: 16, y: 19))
                if first {
                    path.move(to: .init(x: 0, y: 10))
                    path.addLine(to: .init(x: 0, y: 38))
                }
            }
            .stroke(Color.subtle.opacity(0.42), lineWidth: 1.3).frame(width: 17)
            Text(title).font(.system(size: 13, weight: .medium)).fixedSize()
            Spacer()
            values(cpu: cpu, memory: memory, fill: fraction)
        }
        .padding(.leading, 45).padding(.trailing, 12).frame(height: 38)
        .opacity(fraction).offset(x: 8 * (1 - fraction))
    }

    private func values(cpu: Int, memory: String, fill: Double = 0) -> some View {
        HStack(spacing: 0) {
            Text("\(cpu)%").frame(width: 72, alignment: .trailing)
                .background(alignment: .trailing) {
                    Capsule().fill(Color.sunny.opacity(0.40))
                        .frame(width: 0.72 * Double(cpu) * fill, height: 23).offset(x: 7)
                }
            Text(memory).frame(width: 80, alignment: .trailing)
        }
        .font(.value(13))
    }
}
