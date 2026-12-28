import SwiftUI

private enum UsageMetric: String, CaseIterable, Identifiable {
    case keys = "键盘按键"
    case clicks = "鼠标点击"
    case scrolls = "滚动事件"
    case movement = "指针移动"
    case distance = "滚动距离"

    var id: Self { self }
    var unit: String { self == .distance || self == .movement ? "pt" : "次" }
    var symbol: String {
        switch self {
        case .keys: "keyboard"
        case .clicks: "computermouse"
        case .scrolls: "arrow.up.arrow.down"
        case .movement: "cursorarrow.motionlines"
        case .distance: "arrow.up.and.down"
        }
    }
    func value(_ day: UsageDay) -> Double {
        switch self {
        case .keys: Double(day.keys)
        case .clicks: Double(day.clicks)
        case .scrolls: Double(day.scrolls)
        case .movement: day.movement
        case .distance: day.scrollDistance
        }
    }
    func text(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }
}

struct UsagePage: View {
    let store: UsageStore
    @State private var metric = UsageMetric.keys
    @State private var range = 7
    @State private var clear = false
    private let initialRhythm: Bool
    @State private var showRhythm: Bool
    private var inRhythm: Bool { store.enabled && showRhythm }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var selection

    init(store: UsageStore, initialRhythm: Bool = false) {
        self.store = store
        self.initialRhythm = initialRhythm
        _showRhythm = State(initialValue: initialRhythm)
    }

    private var hasData: Bool {
        store.days.contains { day in
            day.keys > 0 || day.clicks > 0 || day.scrolls > 0 || day.movement > 0 || day.scrollDistance > 0
        }
    }

    var body: some View {
        let available = store.enabled || hasData
        HStack(spacing: 16) {
            Group {
                if available {
                    VStack(spacing: 16) {
                        counts
                        Group {
                            if inRhythm {
                                RhythmChart(rhythm: store.rhythm)
                            } else {
                                UsageTrend(days: Array(store.days.suffix(range)), metric: metric, range: $range)
                            }
                        }
                        .usageCard(width: 540, height: 282)
                    }
                } else {
                    UsageWelcome().usageCard(width: 540, height: 468)
                }
            }
            .transition(.opacity)
            VStack(spacing: 16) {
                options.usageCard(width: 312, height: 226)
                distances.usageCard(width: 312, height: 226)
            }
        }
        .frame(width: 868, height: 468)
        .buttonStyle(SoftPress())
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .environment(\.colorScheme, .light)
        .animation(reduce ? nil : .easeOut(duration: 0.18), value: available)
        .onChange(of: initialRhythm) { _, requested in showRhythm = requested }
        .onChange(of: store.enabled) { _, enabled in
            if !enabled { showRhythm = false }
        }
        .onChange(of: store.distanceEnabled) { _, enabled in
            if !enabled, metric == .movement || metric == .distance,
                !store.days.contains(where: { metric.value($0) > 0 })
            {
                metric = .keys
            }
        }
        .alert("清除键鼠统计？", isPresented: $clear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                metric = .keys
                store.clear()
            }
        } message: {
            Text("将删除本机保存的全部键鼠计数和距离，包括今天的数据。此操作无法撤销。")
        }
    }

    private var counts: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(inRhythm ? "本次节奏" : "今日键鼠").font(.system(size: 16, weight: .semibold))
                Group {
                    if inRhythm {
                        if let start = store.rhythm.started {
                            Text("\(start, format: .dateTime.hour().minute()) 开始")
                        }
                    } else {
                        Text(store.today.date, format: .dateTime.month().day().weekday(.wide))
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                Spacer()
                if store.enabled {
                    HStack(spacing: 2) {
                        modeButton("次数", rhythm: false)
                        modeButton("节奏", rhythm: true)
                    }
                    .padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 12))
                }
            }
            Spacer().frame(height: 7)
            if inRhythm {
                RhythmSummary(rhythm: store.rhythm)
            } else {
                totals
            }
        }
        .usageCard(width: 540, height: 170, vertical: 13)
    }

    private func modeButton(_ title: String, rhythm: Bool) -> some View {
        let selected = rhythm == inRhythm
        return Button {
            withAnimation(reduce ? nil : .easeOut(duration: 0.19)) { showRhythm = rhythm }
        } label: {
            Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.onSurface : Color.subtle)
                .frame(width: 54, height: 27)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 9).fill(Color.white)
                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "mode", in: selection)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach([UsageMetric.keys, .clicks, .scrolls]) { item in
                    let active = item == metric
                    let number = item.value(store.today)
                    Button {
                        select(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: item.symbol).frame(width: 18)
                                Text(item.rawValue).fontWeight(.medium)
                            }
                            .foregroundStyle(active ? Color.onSurface : Color.subtle)
                            Text(item.text(number)).font(.value(32)).tracking(-0.7)
                                .lineLimit(1).minimumScaleFactor(0.55)
                        }
                        .padding(.horizontal, 13).frame(maxWidth: .infinity, minHeight: 83, alignment: .leading)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(Color.sunny).matchedGeometryEffect(id: "metric", in: selection)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help("查看" + item.rawValue + "趋势")
                }
            }
            .padding(.horizontal, -7)
            Spacer(minLength: 2)
            HStack(spacing: 12) {
                Text("左键  \(store.today.left.formatted())")
                Text("右键  \(store.today.right.formatted())")
                Spacer()
                Text("每日零点重新计数")
            }
            .foregroundStyle(Color.subtle).font(.system(size: 12)).monospacedDigit()
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("本机统计").font(.system(size: 16, weight: .semibold))
                Spacer()
                if hasData {
                    Button("清除记录") { clear = true }.font(.system(size: 12)).foregroundStyle(Color.subtle)
                }
            }
            Spacer()
            Text("每日合计在本机保留 30 天。\n输入节奏只在本次统计中可见。\n不读取键码或输入内容，不保存坐标。")
                .font(.system(size: 13)).lineSpacing(5).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                store.setEnabled(!store.enabled)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.enabled ? "pause.fill" : "play.fill").font(.system(size: 11))
                    Text(store.enabled ? "暂停统计" : hasData ? "继续统计" : "开启本机统计")
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(store.enabled ? Color.onSurface : .white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(store.enabled ? Color.canvasBase : Color.onSurface, in: .rect(cornerRadius: 12))
            }
        }
    }

    private var distances: some View {
        let enabled = store.distanceEnabled
        let active = enabled && store.enabled && store.distanceAvailable
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("今日距离").font(.system(size: 16, weight: .semibold))
                Spacer()
                Toggle("统计距离", isOn: Binding(get: { enabled }, set: { store.setDistanceEnabled($0) }))
                    .toggleStyle(UsageSwitch()).disabled(!store.enabled && !enabled)
                    .help("单独统计鼠标和滚动的移动量，只保存合计")
            }
            Spacer()
            ForEach([UsageMetric.movement, .distance]) { item in
                let number = item.value(store.today)
                let available = active || store.days.contains { item.value($0) > 0 }
                Button {
                    select(item)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol).frame(width: 17)
                        Text(item.rawValue)
                        Spacer()
                        Text(number > 0 || active ? item.text(number) : "—")
                            .font(.value(18)).lineLimit(1).minimumScaleFactor(0.66)
                        Text("pt").foregroundStyle(Color.subtle)
                    }
                    .padding(.horizontal, 8).frame(height: 38)
                    .background(
                        item == metric && !inRhythm ? Color.sunny : Color.canvasBase.opacity(0.6),
                        in: .rect(cornerRadius: 11))
                }
                .disabled(!available)
                .accessibilityAddTraits(item == metric && !inRhythm ? .isSelected : [])
                .help("查看" + item.rawValue + "趋势")
                if item == .movement { Spacer().frame(height: 5) }
            }
            Spacer()
            Text(distanceNote).font(.system(size: 12)).foregroundStyle(Color.subtle)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var distanceNote: String {
        if !store.enabled { return "开启本机统计后，可单独启用距离估算。" }
        if store.distanceEnabled && !store.distanceAvailable { return "暂时无法统计距离。请检查系统权限。" }
        return "按屏幕点（pt）估算，不记录移动轨迹。"
    }

    private func select(_ next: UsageMetric) {
        withAnimation(reduce ? nil : .snappy(duration: 0.21)) {
            showRhythm = false
            metric = next
        }
    }
}

extension View {
    fileprivate func usageCard(width: CGFloat, height: CGFloat, vertical: CGFloat = 23) -> some View {
        self.padding(.horizontal, 24).padding(.vertical, vertical)
            .frame(width: width, height: height).modifier(SurfaceStyle())
    }
}

private struct UsageSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(reduce ? nil : .smooth(duration: 0.17)) { configuration.isOn.toggle() }
        } label: {
            Capsule().fill(configuration.isOn ? Color.sunny : Color.separatorLine)
                .frame(width: 37, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16).padding(3)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                }
        }
        .opacity(enabled ? 1 : 0.55)
        .accessibilityLabel("统计距离").accessibilityValue(configuration.isOn ? "开" : "关")
    }
}

private struct UsageTrend: View {
    let days: [UsageDay]
    let metric: UsageMetric
    @Binding var range: Int
    @State private var focus: Date?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let total = days.reduce(0) { $0 + metric.value($1) }
        let selected = days.first { $0.date == focus }
        let maximum = days.map(metric.value).max() ?? 0
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(metric.rawValue + "趋势").font(.system(size: 16, weight: .semibold))
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7, 30], id: \.self) { period in
                        Button {
                            focus = nil
                            withAnimation(reduce ? nil : .easeOut(duration: 0.16)) { range = period }
                        } label: {
                            Text("\(period) 天")
                                .font(.system(size: 12, weight: range == period ? .semibold : .medium))
                                .foregroundStyle(range == period ? Color.onSurface : Color.subtle)
                                .frame(width: 54, height: 28)
                                .background {
                                    if period == range {
                                        RoundedRectangle(cornerRadius: 9).fill(.white)
                                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(range == period ? .isSelected : [])
                    }
                }
                .padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 12))
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(selected.map { date($0.date) } ?? "合计").foregroundStyle(Color.subtle)
                Text(metric.text(selected.map(metric.value) ?? total)).font(.value(23))
                Text(metric.unit).foregroundStyle(Color.subtle)
                Spacer()
                if metric == .clicks {
                    let left = selected?.left ?? days.reduce(0) { $0 + $1.left }
                    let right = selected?.right ?? days.reduce(0) { $0 + $1.right }
                    Text("左键 \(left.formatted())  ·  右键 \(right.formatted())")
                        .foregroundStyle(Color.subtle)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(height: 46)
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(days.count, 1))
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(days, id: \.date) { day in
                        let active = focus == day.date
                        let number = metric.value(day)
                        let ratio = maximum > 0 ? max(0, min(1, number / maximum)) : 0
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 7).fill(Color.canvasBase.opacity(0.79))
                            RoundedRectangle(cornerRadius: 7)
                                .fill(
                                    active || focus == nil && day.date == days.last?.date
                                        ? Color.sunny : number > 0 ? Color.onSurface : Color.separatorLine
                                )
                                .frame(height: max(number > 0 ? 5 : 2, geo.size.height * ratio))
                        }
                        .frame(width: max(1, step * (range == 7 ? 0.59 : 0.71)))
                        .frame(width: step, height: geo.size.height)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(date(day.date))，\(metric.text(number)) \(metric.unit)")
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        guard step > 0 else { return }
                        let i = Int(point.x / step)
                        focus = days.indices.contains(i) ? days[i].date : nil
                    case .ended: focus = nil
                    }
                }
                .animation(reduce ? nil : .smooth(duration: 0.2), value: metric)
            }
            .padding(.top, 7)
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(days.count, 1))
                ForEach(days.indices, id: \.self) { i in
                    if range == 7 || i == 0 || i == days.count - 1 || i % 6 == 0 {
                        let middle = (CGFloat(i) + 0.5) * step
                        Text(i == days.count - 1 ? "今天" : date(days[i].date))
                            .fixedSize()
                            .position(x: max(16, min(geo.size.width - 16, middle)), y: 7)
                    }
                }
            }
            .frame(height: 14)
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            .padding(.top, 11)
        }
        .onDisappear { focus = nil }
    }

    private func date(_ day: Date) -> String {
        let values = Calendar.current.dateComponents([.month, .day], from: day)
        return "\(values.month ?? 0)/\(values.day ?? 0)"
    }
}

private struct UsageWelcome: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(alignment: .center, spacing: 24) {
                keyboard.rotationEffect(.degrees(-5))
                mouse.rotationEffect(.degrees(8))
            }
            .padding(.bottom, 46)
            .accessibilityHidden(true)
            Text("键鼠统计未开启").font(.system(size: 22, weight: .semibold))
            Text("开启后可查看每天的按键、左右键点击和滚动次数。")
                .foregroundStyle(Color.subtle).font(.system(size: 13.5)).padding(.top, 11)
            HStack(spacing: 7) {
                Image(systemName: "chart.bar.fill")
                Text("支持 7 天、30 天趋势和实时输入节奏")
            }
            .foregroundStyle(Color.subtle).font(.system(size: 12.5, weight: .medium))
            .padding(.top, 14)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var keyboard: some View {
        VStack(spacing: 5) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 5) {
                    let count = [10, 9, 9, 5][row]
                    ForEach(0..<count, id: \.self) { key in
                        let space = row == 3 && key == 2
                        let wide = (row == 1 && key == 8) || (row == 2 && key == 0)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(space ? Color.sunny : row == 0 && key == 0 ? Color.onSurface : Color.white)
                            .frame(width: space ? 152 : wide ? 48 : 22, height: 21)
                            .overlay { if space { PulseMark().frame(width: 14, height: 14) } }
                            .shadow(color: .black.opacity(0.15), radius: 0.8, y: 1.5)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.separatorLine, in: .rect(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.onSurface.opacity(0.09)))
        .shadow(color: .black.opacity(0.14), radius: 0.5, y: 2.5)
        .shadow(color: .black.opacity(0.08), radius: 10, y: 9)
    }

    private var mouse: some View {
        RoundedRectangle(cornerRadius: 34, style: .continuous)
            .fill(Color.onSurface)
            .frame(width: 68, height: 109)
            .overlay(alignment: .top) {
                Capsule().fill(Color.sunny).frame(width: 7, height: 21).padding(.top, 19)
            }
            .shadow(color: .black.opacity(0.13), radius: 7, y: 7)
    }
}
