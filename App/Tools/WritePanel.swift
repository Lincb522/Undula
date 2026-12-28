import SwiftUI

struct WritePanel: View {
    let model: Monitor
    private var tracker: WriteTracker { model.writeTracker }
    @State private var selection: WriteTracker.Owner?
    @State private var confirming = false
    @State private var restart = false
    @State private var stale: WriteTracker.Owner?
    private var selected: WriteTracker.Writer? { tracker.writers.first { $0.id == selection } }
    private var motion: Animation? { model.reduce ? nil : .snappy(duration: 0.24) }

    var body: some View {
        Group {
            if tracker.startedAt == nil { introduction }
            else { session }
        }
        .frame(width: 816, height: 335)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress())
        .alert(restart ? "重新追踪？" : "清空写入记录？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button(restart ? "清空并开始" : "清空", role: .destructive) {
                selection = nil
                stale = nil
                tracker.clear()
                if restart { tracker.start() }
            }
        } message: {
            Text("本次的进程排行和写入趋势将被清除。")
        }
        .animation(motion, value: tracker.startedAt == nil)
    }

    private var introduction: some View {
        HStack(spacing: 52) {
            ZStack {
                RoundedRectangle(cornerRadius: 21).fill(Color.canvasBase)
                DriveDrawing()
            }.frame(width: 331)
            VStack(alignment: .leading, spacing: 18) {
                Text("哪些进程在写入磁盘？").font(.system(size: 23, weight: .bold))
                VStack(alignment: .leading, spacing: 12) {
                    hint("chart.bar.fill", "按新增写入量排行，点进程看速率和峰值。")
                    hint("clock", "每 5 秒读取一次，1 小时后自动停止。")
                    hint("lock", "不读取文件名和内容，记录只留在内存里。")
                }.foregroundStyle(Color.subtle)
                Button { tracker.start() } label: {
                    Label("开始追踪", systemImage: "play.fill")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 24).frame(height: 43)
                        .background(Color.onSurface, in: .rect(cornerRadius: 14))
                }.padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
    }

    private func hint(_ symbol: String, _ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 19)
            Text(message)
        }.fixedSize()
    }

    private var session: some View {
        VStack(spacing: 15) {
            HStack(spacing: 10) {
                Circle().fill(tracker.isRunning ? Color.sunny : Color.subtle.opacity(0.5)).frame(width: 9, height: 9)
                Text(tracker.notice ?? (tracker.isRunning ? "追踪中" : "已结束"))
                    .font(.system(size: 16, weight: .bold))
                if let start = tracker.startedAt {
                    Text(ChargeClock.time(start) + " — " + (tracker.sampledAt.map { ChargeClock.time($0) } ?? ""))
                        .monospacedDigit().foregroundStyle(Color.subtle)
                }
                Spacer()
                Text(tracker.isRunning ? "最多追踪 1 小时" : "本次写入")
                    .foregroundStyle(Color.subtle)
                if !tracker.isRunning {
                    Text(diskAmount(Double(tracker.total))).font(.value(15))
                    Button { restart = false; confirming = true } label: {
                        Image(systemName: "trash").frame(width: 35, height: 35)
                            .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                    }.accessibilityLabel("清空写入记录").help("清空写入记录")
                }
                Button {
                    if tracker.isRunning { tracker.stop() }
                    else { restart = true; confirming = true }
                } label: {
                    Label(tracker.isRunning ? "停止追踪" : "重新追踪",
                          systemImage: tracker.isRunning ? "stop.fill" : "arrow.clockwise")
                        .fontWeight(.semibold).padding(.horizontal, 15).frame(height: 35)
                        .background(tracker.isRunning ? Color.sunny : .onSurface, in: .rect(cornerRadius: 11))
                        .foregroundStyle(tracker.isRunning ? Color.onSurface : .white)
                }
            }.frame(height: 36)
            HStack(spacing: 20) {
                ranking.frame(width: 365)
                details
            }
        }
    }

    private var ranking: some View {
        VStack(spacing: 7) {
            HStack {
                Text("写入排行").fontWeight(.semibold)
                Text(tracker.clipped ? "仅保留前 512 项" : "\(tracker.writers.count) 个进程")
                    .foregroundStyle(Color.subtle)
                Spacer()
                Text("新增写入").foregroundStyle(Color.subtle)
            }.padding(.horizontal, 10).padding(.trailing, 13).frame(height: 26)
            if tracker.writers.isEmpty {
                Text(tracker.notice ?? (tracker.isRunning && tracker.buckets.isEmpty ? "等待下一次采样" : "暂未观测到新增写入"))
                    .foregroundStyle(Color.subtle).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(tracker.writers) { row in
                            let active = selection == row.id
                            Button {
                                withAnimation(motion) {
                                    selection = active ? nil : row.id
                                    stale = nil
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            SingleLineText(row.name).fontWeight(.semibold)
                                                .allowsHitTesting(false)
                                            Text(String(row.id.pid)).monospacedDigit().font(.system(size: 11.5))
                                                .foregroundStyle(Color.subtle).fixedSize()
                                        }
                                        GeometryReader { geo in
                                            let ratio = Double(row.bytes) / Double(max(1, tracker.writers.first?.bytes ?? 1))
                                            Capsule().fill(Color.separatorLine)
                                            Capsule().fill(active ? Color.sunny : Color.onSurface)
                                                .frame(width: max(2, geo.size.width * ratio))
                                        }.frame(height: 4)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(diskAmount(Double(row.bytes))).font(.value(14)).monospacedDigit()
                                        .fixedSize().frame(width: 92, alignment: .trailing)
                                }.padding(.horizontal, 11).frame(height: 47)
                                .background(active ? Color.canvasBase : .clear, in: .rect(cornerRadius: 13))
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .help(row.name + "  ·  PID " + String(row.id.pid))
                        }
                    }.padding(.trailing, 14)
                }
            }
        }
    }

    private var details: some View {
        let row = selected
        let owner = row?.id
        let peakAt = row == nil ? tracker.peakAt : row?.peakAt
        let last = tracker.buckets.last?.value(for: owner)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                SingleLineText(row?.name ?? "全部进程").font(.system(size: 17, weight: .bold))
                Spacer(minLength: 0)
                if let owner {
                    if stale == owner {
                        Text("无法定位").foregroundStyle(Color.subtle)
                    } else {
                        Button {
                            if let process = owner.process() { model.locate(process) }
                            else { stale = owner }
                        } label: {
                            Label("定位", systemImage: "scope").fontWeight(.medium)
                        }
                    }
                    Button { selection = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 26).background(.white, in: .circle)
                    }.accessibilityLabel("显示全部进程")
                } else {
                    Text("最近 60 次采样").font(.system(size: 12)).foregroundStyle(Color.subtle)
                }
            }.frame(height: 28)
            Spacer()
            HStack(spacing: 10) {
                metric("新增写入", diskAmount(Double(row?.bytes ?? tracker.total)))
                metric("最近速率", last.map { diskAmount($0) + "/s" } ?? "—")
                metric("峰值速率", peakAt == nil ? "—" : diskAmount(row?.peak ?? tracker.peak) + "/s")
            }
            Spacer()
            WriteBars(buckets: tracker.buckets, owner: owner, peakAt: peakAt).frame(height: 82)
                .id(owner).transition(.opacity)
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(Color.subtle)
                Text(peakAt.map { "峰值  " + ChargeClock.time($0) } ?? "暂无峰值").monospacedDigit()
                Spacer()
                if let peakAt, model.dayLog.enabled {
                    let range = peakAt.addingTimeInterval(-30)...peakAt.addingTimeInterval(30)
                    if hasReading(in: range) {
                        Button { model.openDay(range: range, focus: peakAt) } label: {
                            Label("看时间轴", systemImage: "arrow.up.right")
                                .fontWeight(.semibold).padding(.horizontal, 12).frame(height: 31)
                                .background(Color.sunny, in: .rect(cornerRadius: 10))
                        }.help("查看峰值前后 30 秒内已有的整机采样")
                    }
                }
            }.frame(height: 32)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvasBase, in: .rect(cornerRadius: 21))
    }

    private func hasReading(in range: ClosedRange<Date>) -> Bool {
        _ = model.dayLog.revision
        let points = model.dayLog.points
        var start = 0, end = points.count
        while start < end {
            let middle = (start + end) / 2
            if points[middle].date < range.lowerBound { start = middle + 1 }
            else { end = middle }
        }
        return start < points.count && range.contains(points[start].date)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.subtle)
            Text(value).font(.value(17)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func diskAmount(_ bytes: Double) -> String {
    var value = bytes
    let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
    var index = 0
    while value >= 999.5 && index < units.count - 1 { value /= 1000; index += 1 }
    return String(format: value < 100 && index > 0 ? "%.1f" : "%.0f", value) + " " + units[index]
}

private struct WriteBars: View {
    let buckets: [WriteTracker.Bucket]
    let owner: WriteTracker.Owner?
    let peakAt: Date?
    var body: some View {
        let top = buckets.compactMap { $0.value(for: owner) }.max() ?? 0
        Canvas { context, size in
            let step = size.width / 60
            for index in 0..<60 {
                let x = CGFloat(index) * step
                let offset = index - (60 - buckets.count)
                guard offset >= 0, let speed = buckets[offset].value(for: owner) else {
                    let dot = Path(ellipseIn: CGRect(x: x, y: size.height - 3, width: 3, height: 3))
                    context.fill(dot, with: .color(.subtle.opacity(0.25)))
                    continue
                }
                let height = max(4, size.height * speed / max(1, top))
                let shape = Path(roundedRect: CGRect(x: x, y: size.height-height, width: step*0.68, height: height),
                                 cornerRadius: 2)
                let peak = peakAt != nil && buckets[offset].date == peakAt
                context.fill(shape, with: .color(peak ? .sunny : speed == 0 ? .subtle.opacity(0.4) : .onSurface))
            }
        }
        .accessibilityLabel("最近 60 次采样的写入速率")
        .accessibilityValue(top > 0 ? "图中峰值 " + diskAmount(top) + "/s" : "暂无写入")
    }
}

private struct DriveDrawing: View {
    var body: some View {
        ZStack {
            Circle().fill(Color.sunny).frame(width: 149, height: 149).offset(x: 23, y: -8)
            Canvas { context, _ in
                func box(_ rect: CGRect, _ color: Color, _ radius: CGFloat) {
                    context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
                }
                for offset: CGFloat in [0, 28, 56] {
                    box(CGRect(x: 19, y: offset + 34, width: 156, height: 43), .onSurface, 13)
                    box(CGRect(x: 24, y: offset + 39, width: 146, height: 32), .white, 8)
                    box(CGRect(x: 39, y: offset + 49, width: 39, height: 5), .onSurface, 2.5)
                    box(CGRect(x: 38, y: offset + 58, width: 14, height: 4), .canvasBase, 2)
                    box(CGRect(x: 146, y: offset + 49, width: 8, height: 8), .onSurface, 4)
                }
            }.frame(width: 195, height: 153).rotationEffect(.degrees(-8))
            Image(systemName: "arrow.down").font(.system(size: 28, weight: .bold))
                .frame(width: 52, height: 52).background(Color.sunny, in: .circle)
                .overlay(Circle().stroke(Color.onSurface, lineWidth: 4))
                .offset(x: 55, y: 46)
        }.accessibilityHidden(true)
    }
}
