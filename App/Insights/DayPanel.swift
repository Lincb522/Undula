import SwiftUI

struct DayPanel: View {
    let model: Monitor
    @State private var trace: DayTrace?
    @State private var span = 86400
    @State private var upload = false
    @State private var pinned: Date?
    @State private var hovered: Date?
    @State private var zoom: ClosedRange<Date>?
    private var log: DayLog { model.dayLog }
    private var range: ClosedRange<Date>? { zoom ?? model.dayRange }
    private var motion: Animation? { model.reduce ? nil : .smooth(duration: 0.22) }

    private struct Key: Equatable {
        let revision: Int
        let range: ClosedRange<Date>?
        let span: Int
        let upload: Bool
    }

    var body: some View {
        let key = Key(revision: log.revision, range: range, span: span, upload: upload)
        Group {
            if !log.enabled {
                VStack(spacing: 2) {
                    EmptyInsight(title: "时间轴已关闭", message: "开启后，从下一次采样开始记录。", icon: "clock")
                    InsightLink(name: "数据与隐私") { model.settings(.privacy) }
                }.padding(.vertical, 36)
            } else if let trace {
                timeline(trace)
            } else if range != nil {
                VStack {
                    EmptyInsight(title: "这段时间没有读数", message: "所选时段可能已超出最近 24 小时。", icon: "clock")
                    InsightLink(name: "查看全部") { reset(86400) }
                }.padding(.vertical, 30)
            } else {
                EmptyInsight(title: log.loading ? "正在读取时间轴" : "等待采样",
                             message: "保留最近 24 小时的整机读数。", icon: "clock.arrow.circlepath")
            }
        }
        .onChange(of: key, initial: true) {
            trace = DayTrace(log.points, range: key.range, span: Double(key.span), upload: key.upload)
            if let requested = model.dayFocus, key.range?.contains(requested) == true, trace != nil {
                pinned = requested
                model.dayFocus = nil
            }
            if let pinned, trace?.range.contains(pinned) != true { self.pinned = nil }
        }
    }

    private func reset(_ seconds: Int) {
        span = seconds
        pinned = nil
        hovered = nil
        model.dayRange = nil
        model.dayOrigin = nil
        zoom = nil
    }

    private func timeline(_ trace: DayTrace) -> some View {
        let date = pinned ?? hovered ?? trace.latest?.date ?? trace.range.upperBound
        let point = trace.reading(date, points: log.points)
        let cursor = point?.date ?? date
        let fraction = trace.fraction(cursor)
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(ChargeClock.stamp(cursor, seconds: true))
                    .font(.system(size: 17, weight: .bold)).monospacedDigit().fixedSize()
                if let tag = point?.alertName ?? (point == nil ? "采样中断" : point?.onBattery == true ? "电池供电" : nil) {
                    Text(tag).font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(point?.alertName == nil ? Color.canvasBase : Color.sunny, in: .capsule)
                }
                Spacer(minLength: 4)
                if range != nil {
                    Button {
                        if zoom != nil { zoom = nil; pinned = nil }
                        else if let origin = model.dayOrigin {
                            model.openInsights(origin)
                        } else if model.feature == .xcode || model.feature == .tools { model.closeInsights() }
                        else { reset(86400) }
                    } label: {
                        Label(zoom != nil ? "缩回" : "返回", systemImage: "arrow.left").fontWeight(.medium)
                    }.padding(.trailing, 5)
                }
                ForEach([900, 3600, 21600, 86400], id: \.self) { seconds in
                    let active = range == nil && seconds == span
                    Button { withAnimation(motion) { reset(seconds) } } label: {
                        Text(seconds == 900 ? "15 分钟" : "\(seconds / 3600) 小时")
                            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                            .frame(width: 63, height: 30)
                            .background(active ? Color.onSurface : Color.canvasBase, in: .rect(cornerRadius: 10))
                            .foregroundStyle(active ? .white : Color.onSurface)
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
            }.frame(height: 33)
            Spacer()
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 0) {
                    value("CPU", Metric.cpu.value(point?.cpu))
                    value("已用内存", Metric.ram.value(point?.memoryGB))
                    Button { upload.toggle() } label: {
                        value(upload ? "上传  ⇅" : "下载  ⇅", Metric.net.value(upload ? point?.upMB : point?.downMB))
                    }.help("切换上传和下载")
                    value("电池", Metric.power.value(point?.battery))
                }.frame(width: 132)
                VStack(spacing: 4) {
                    ZStack(alignment: .leading) {
                        VStack(spacing: 0) {
                            DayLane(series: trace.cpu, fixedMax: 100)
                            DayLane(series: trace.ram)
                            DayLane(series: trace.network)
                            DayLane(series: trace.battery, fixedMax: 100)
                        }
                        GeometryReader { geo in
                            Rectangle().fill(point == nil ? Color.subtle : Color.sunny).frame(width: 2)
                                .offset(x: geo.size.width * fraction - 1)
                            if let point {
                                let lanes = [trace.cpu, trace.ram, trace.network, trace.battery]
                                let values = [point.cpu, point.memoryGB, upload ? point.upMB : point.downMB, point.battery]
                                ForEach(0..<4, id: \.self) { i in
                                    if let y = values[i] {
                                        let line = DayLane(series: lanes[i], fixedMax: i == 0 || i == 3 ? 100 : nil)
                                        Circle().fill(Color.sunny).frame(width: 9, height: 9)
                                            .overlay(Circle().stroke(Color.onSurface, lineWidth: 1.5))
                                            .position(x: geo.size.width * fraction, y: CGFloat(i * 54) + line.y(y))
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 216).contentShape(Rectangle())
                    .overlay {
                        GeometryReader { geo in
                            let width = max(1, geo.size.width)
                            Color.clear.contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    if case .active(let location) = phase {
                                        hovered = time(location.x / width, trace)
                                    } else { hovered = nil }
                                }
                                .gesture(DragGesture(minimumDistance: 0).onChanged { position in
                                    pinned = time(position.location.x / width, trace)
                                })
                        }
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("时间轴")
                    .accessibilityValue(ChargeClock.stamp(cursor, seconds: true))
                    .accessibilityAdjustableAction { direction in
                        pinned = time(fraction + (direction == .increment ? 0.01 : -0.01), trace)
                    }
                    HStack {
                        ForEach(0..<5, id: \.self) { index in
                            if index > 0 { Spacer() }
                            Text(ChargeClock.time(time(Double(index)/4, trace), seconds: trace.duration < 600))
                                .monospacedDigit()
                        }
                    }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.subtle)
                }.padding(.horizontal, 4)
            }.frame(height: 236)
            Spacer()
            actions(trace, cursor: cursor)
        }.frame(width: 816, height: 335)
    }

    private func time(_ fraction: Double, _ trace: DayTrace) -> Date {
        min(trace.range.upperBound, trace.range.lowerBound.addingTimeInterval(max(0, fraction) * trace.duration))
    }

    private func value(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
            Text(value).font(.value(17)).monospacedDigit().fixedSize()
        }.frame(width: 132, height: 54, alignment: .leading)
    }

    private func actions(_ trace: DayTrace, cursor: Date) -> some View {
        HStack(spacing: 13) {
            if let peak = trace.cpu.peak {
                Button { pinned = peak.date } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right")
                        Text("CPU 峰值  " + Metric.cpu.value(peak.cpu))
                    }.fontWeight(.semibold).padding(.horizontal, 12).frame(height: 31)
                        .background(Color.sunny, in: .rect(cornerRadius: 10))
                }.help("定位到 CPU 峰值")
            }
            if !trace.events.isEmpty {
                Menu {
                    ForEach(trace.events.suffix(100).reversed(), id: \.date) { event in
                        Button(ChargeClock.stamp(event.date, seconds: true) + "  " + (event.alertName ?? "")) {
                            pinned = event.date
                        }
                    }
                } label: {
                    Text("高负载 \(trace.events.count) 段")
                }.menuStyle(.borderlessButton).fixedSize().help("定位最近 100 段负载变化")
            }
            Spacer(minLength: 0)
            if pinned != nil {
                Button("解除定位") { pinned = nil }.fontWeight(.medium)
            } else {
                Text("拖动定位").foregroundStyle(Color.subtle)
            }
            if trace.duration > 180 && zoom == nil {
                Button("放大前后 1 分钟") {
                    pinned = cursor
                    zoom = max(trace.range.lowerBound, cursor.addingTimeInterval(-60))...min(trace.range.upperBound, cursor.addingTimeInterval(60))
                }.fontWeight(.medium)
            }
            InsightLink(name: "构建体检", icon: "hammer") {
                model.buildAtCursor = cursor
                model.openInsights(.builds)
            }
            InsightLink(name: "掉电时段", icon: "battery.50percent") {
                model.selectedDischarge = cursor
                model.showRest = false
                model.openInsights(.rest)
            }
        }.font(.system(size: 12.5)).frame(height: 34)
    }
}

private struct DayLane: View {
    let series: DayTrace.Series
    var fixedMax: Double? = nil

    func y(_ value: Double) -> CGFloat {
        let ceiling = max(0.01, fixedMax ?? series.highest)
        return 46 - min(1, max(0, value / ceiling)) * 38
    }

    var body: some View {
        Canvas { context, size in
            var lines = Path(), fill = Path(), extents = Path()
            var last: CGPoint?
            var start: CGPoint?
            func finish() {
                guard let start, let last else { return }
                fill.addLine(to: CGPoint(x: last.x, y: 48))
                fill.addLine(to: CGPoint(x: start.x, y: 48))
                fill.closeSubpath()
            }
            for column in series.columns {
                let top = CGPoint(x: column.offset * size.width, y: y(column.high))
                let low = CGPoint(x: top.x, y: y(column.low))
                if !column.connected {
                    finish()
                    start = top
                    lines.move(to: top)
                    fill.move(to: top)
                    extents.addEllipse(in: CGRect(x: top.x-0.65, y: top.y-0.65, width: 1.3, height: 1.3))
                } else {
                    lines.addLine(to: top)
                    fill.addLine(to: top)
                }
                if column.low != column.high { extents.move(to: top); extents.addLine(to: low) }
                last = top
            }
            finish()
            context.fill(fill, with: .linearGradient(Gradient(colors: [.onSurface.opacity(0.13), .onSurface.opacity(0.01)]),
                                                   startPoint: .zero, endPoint: CGPoint(x: 0, y: 49)))
            context.stroke(extents, with: .color(.onSurface.opacity(0.34)), lineWidth: 1)
            context.stroke(lines, with: .color(.onSurface), style: StrokeStyle(lineWidth: 1.65, lineJoin: .round))
        }.frame(height: 54)
        .overlay(alignment: .bottom) { Color.separatorLine.frame(height: 0.7) }
    }
}
