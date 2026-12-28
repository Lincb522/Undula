import SwiftUI

struct RhythmSummary: View {
    let rhythm: UsageRhythm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                figure("活跃", "clock", rhythm.activeMinutes, primary: true)
                figure("当前连续", "link", rhythm.streakMinutes)
                figure("最长连续", "flag", rhythm.longestMinutes)
            }
            .padding(.horizontal, -7)
            Spacer(minLength: 2)
            HStack {
                Text("有按键、点击或滚动的分钟计为活跃")
                Spacer()
                if rhythm.quietMinutes > 0 {
                    Text("已间隔 \(rhythm.quietMinutes) 分钟")
                } else {
                    Text("静默满一整分钟后中断")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Color.subtle)
        }
    }

    private func figure(_ name: String, _ icon: String, _ value: Int, primary: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: icon).frame(width: 18)
                Text(name).fontWeight(.medium)
            }
            .foregroundStyle(primary ? Color.onSurface : Color.subtle)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value.formatted()).font(.value(32)).tracking(-0.7)
                Text("分钟").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(primary ? Color.onSurface : Color.subtle)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, minHeight: 83, alignment: .leading)
        .background(primary ? Color.sunny : Color.clear, in: .rect(cornerRadius: 15))
        .accessibilityElement(children: .combine)
    }
}

struct RhythmChart: View {
    let rhythm: UsageRhythm
    @State private var hover: Int?

    private var total: Int { rhythm.bars.compactMap { $0 }.reduce(0, +) }
    private var active: Int { rhythm.bars.compactMap { $0 }.filter { $0 > 0 }.count }
    private var selected: Int? {
        guard let hover, rhythm.bars.indices.contains(hover) else { return nil }
        return hover
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("近 60 分钟").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("活跃  \(active)  分钟").fontWeight(.medium)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let selected, let date = rhythm.date(for: selected) {
                    Text(date, format: .dateTime.hour().minute()).monospacedDigit()
                    if let count = rhythm.bars[selected] {
                        amount(count)
                    } else {
                        Text("未统计").font(.system(size: 15, weight: .medium))
                    }
                } else {
                    Text("输入合计")
                    amount(total)
                }
                Spacer()
                Text("每格 1 分钟").font(.system(size: 12))
            }
            .foregroundStyle(Color.subtle).frame(height: 46)
            plot.padding(.vertical, 8)
            HStack {
                Text("59 分钟前")
                Spacer()
                Text("30 分钟前")
                Spacer()
                Text("现在")
            }
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
            Spacer().frame(height: 18)
            HStack(spacing: 13) {
                key("活跃", Color.onSurface)
                key("静默", Color.separatorLine)
                Spacer()
                Text("暂停、锁屏、休眠或跨日后重置")
            }
            .font(.system(size: 12)).foregroundStyle(Color.subtle)
        }
    }

    @ViewBuilder private func amount(_ count: Int) -> some View {
        Text(count.formatted()).font(.value(23)).foregroundStyle(Color.onSurface)
        Text("次")
    }

    private func key(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8)
            Text(text)
        }
    }

    private var plot: some View {
        let peak = max(1, rhythm.bars.compactMap { $0 }.max() ?? 0)
        return GeometryReader { proxy in
            let step = proxy.size.width / CGFloat(UsageRhythm.width)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(rhythm.bars.enumerated()), id: \.offset) { index, count in
                    let highlighted = (selected ?? UsageRhythm.width - 1) == index
                    let amount = count ?? 0
                    let height = max(8, proxy.size.height * CGFloat(amount) / CGFloat(peak))
                    ZStack(alignment: .bottom) {
                        if count != nil {
                            Capsule().fill(highlighted ? Color.sunny.opacity(0.2) : Color.canvasBase)
                            Capsule()
                                .fill(
                                    highlighted ? Color.sunny : amount > 0 ? Color.onSurface : Color.separatorLine
                                )
                                .frame(height: amount == 0 ? 6 : height)
                        } else {
                            Circle().fill(highlighted ? Color.sunny : Color.separatorLine)
                                .frame(height: 5)
                        }
                    }
                    .frame(width: max(1, step - 2))
                    .frame(width: step, height: proxy.size.height, alignment: .bottom)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    guard step > 0, point.x.isFinite else { return }
                    hover = min(UsageRhythm.width - 1, max(0, Int(point.x / step)))
                case .ended: hover = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("近一小时活跃 \(active) 分钟，输入 \(total) 次")
        }
    }
}
