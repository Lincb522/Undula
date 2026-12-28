import SwiftUI

enum InsightTab: Int, CaseIterable, Identifiable {
    case day, engine, snapshots, events, builds, rest
    var id: Int { rawValue }
    var title: String { ["时间轴", "监测引擎", "进程快照", "卡顿回放", "构建体检", "续航侦探"][id] }
    var icon: String { ["clock.arrow.circlepath", "waveform.path", "square.on.square", "gobackward", "hammer", "moon.zzz"][id] }
}

struct InsightsFooter: View {
    let model: Monitor
    var body: some View {
        HStack {
            Button { model.closeInsights() } label: {
                Label("返回", systemImage: "arrow.left").fontWeight(.semibold)
            }.buttonStyle(SoftPress()).keyboardShortcut(.cancelAction)
            Spacer()
            if model.insightTab == .snapshots {
                if model.snapshots.baseline != nil {
                    Button {
                        model.snapshotsPaused = true
                        model.snapshots.clear()
                    } label: {
                        Label("清除快照", systemImage: "trash")
                    }.buttonStyle(SoftPress())
                }
                Text("仅在本次运行中保留").foregroundStyle(Color.subtle)
            } else if model.dayLog.storageIssue {
                Label("时间轴存储异常", systemImage: "exclamationmark.circle")
            } else {
                Text("仅本机分析").foregroundStyle(Color.subtle)
            }
            Button { model.settings(.privacy) } label: {
                Label("数据与隐私", systemImage: "hand.raised").fontWeight(.medium)
            }.buttonStyle(SoftPress())
        }.padding(.horizontal, 8).font(.system(size: 12.5))
    }
}

extension Monitor {
    func closeInsights() {
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) { presentation = .page }
        if prefs.taskFocus && canZoomTasks { setWorkspaceWide(true) }
    }
}

struct InsightsPage: View {
    let model: Monitor
    private var tab: InsightTab { model.insightTab }
    @Namespace private var rail
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                Text("洞察").font(.system(size: 22, weight: .bold))
                Spacer()
                ForEach(InsightTab.allCases) { item in
                    let active = tab == item
                    Button {
                        withAnimation(model.reduce ? nil : .snappy(duration: 0.23)) {
                            model.dayRange = nil
                            model.dayOrigin = nil
                            model.insightTab = item
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.icon).font(.system(size: 13, weight: .semibold))
                            Text(item.title).font(.system(size: 13.5, weight: .semibold)).fixedSize()
                        }
                        .frame(width: 112, height: 35)
                        .foregroundStyle(active ? .white : Color.subtle)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 12).fill(Color.onSurface)
                                    .matchedGeometryEffect(id: "insight", in: rail)
                            }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress()).accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(.horizontal, 24).frame(height: 71).background(CleanupSurface())
            Group {
                switch tab {
                case .day: DayPanel(model: model)
                case .engine: EnginePanel(model: model)
                case .snapshots: ProcessSnapshotPanel(model: model)
                case .events: EventList(model: model)
                case .builds: BuildDayPanel(model: model)
                case .rest: BatteryPeriods(model: model)
                }
            }.id(tab).transition(.opacity)
                .padding(.horizontal, 26).padding(.vertical, 23)
                .frame(width: 868, height: 381).background(CleanupSurface())
        }
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress()).frame(width: 868, height: 468)
    }
}

private struct InsightNumber: View {
    let name: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.subtle)
            Text(value).font(.value(24)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InsightLink: View {
    let name: String
    var icon = "arrow.up.right"
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(name).font(.system(size: 12.5, weight: .semibold))
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
            }.padding(.horizontal, 13).frame(height: 32).background(Color.canvasBase, in: .rect(cornerRadius: 11))
        }.fixedSize()
    }
}

private struct EnginePanel: View {
    let model: Monitor
    var body: some View {
        let sample = model.latest
        let current = sample?.engine
        let rows = Array(model.history.suffix(60))
        let maxCPU = rows.compactMap { $0.engine?.cpu }.max()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                PulseMark().frame(width: 26, height: 26)
                Text("Undula 自身开销").font(.system(size: 18, weight: .bold))
                Spacer()
                Text("1 核满载为 100%").foregroundStyle(Color.subtle)
                InsightLink(name: "采样设置") { model.settings(.monitor) }
            }
            Spacer()
            HStack {
                InsightNumber(name: "进程 CPU", value: current?.cpu.map { String(format: "%.2f%%", $0) } ?? "—")
                InsightNumber(name: "物理内存占用", value: RAMSize.text(current?.footprint))
                InsightNumber(name: "实际采样间隔", value: current?.seconds.map { String(format: "%.2f 秒", $0) } ?? "—")
                InsightNumber(name: "系统读数耗时", value: current.map { String(format: "%.2f ms", $0.acquisitionMS) } ?? "—")
            }
            Spacer()
            let limit = max(maxCPU ?? 0, 5)
            Canvas { context, size in
                let pitch = size.width / 60
                for (i, row) in rows.reversed().enumerated() {
                    let x = size.width - CGFloat(i + 1) * pitch
                    let height = max(3, size.height * min(1, (row.engine?.cpu ?? 0) / limit))
                    let rect = CGRect(x: x, y: size.height - height, width: pitch - 4, height: height)
                    let color: Color = row.engine?.cpu == nil ? .separatorLine : (i == 0 || row.engine?.cpu == maxCPU ? .sunny : .onSurface)
                    context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color))
                }
            }.frame(height: 77).accessibilityHidden(true)
            HStack {
                Text("最近 \(rows.count) 次采样").foregroundStyle(Color.subtle)
                Spacer()
                Text("自身 CPU 峰值  " + (maxCPU.map { String(format: "%.2f%%", $0) } ?? "—"))
                    .fontWeight(.semibold).monospacedDigit()
            }.font(.system(size: 12)).padding(.top, 10)
            Spacer()
            HStack(spacing: 24) {
                Label(current?.fallback == true ? "CPU 汇总计数" : "Mach  ·  \(current?.cores ?? 0) 核", systemImage: "cpu")
                    .fixedSize()
                Label(sample?.memoryDetails == nil ? "无内存读数" : "VM 64 位统计", systemImage: "memorychip")
                    .fixedSize()
                HStack(spacing: 6) {
                    Image(systemName: "network").accessibilityHidden(true)
                    SingleLineText(sample?.networkName ?? "未连接")
                }
                Spacer()
                Text(sample?.pressure == nil ? "等待采样" : "内存压力" + (sample?.pressure ?? ""))
                    .fontWeight(.medium).fixedSize()
            }.padding(.horizontal, 16).frame(height: 48).background(Color.canvasBase, in: .rect(cornerRadius: 14))
        }
    }
}

struct EmptyInsight: View {
    let title: String
    let message: String
    let icon: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 27, weight: .semibold))
                .frame(width: 62, height: 62).background(Color.sunny, in: .rect(cornerRadius: 20))
                .rotationEffect(.degrees(-7)).padding(.bottom, 6)
            Text(title).font(.system(size: 18, weight: .semibold))
            SingleLineText(message, alignment: .center).foregroundStyle(Color.subtle)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EventList: View {
    let model: Monitor
    var body: some View {
        let events = LoadEvent.recent(model.history)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("最近 15 分钟").font(.system(size: 18, weight: .bold))
                Text("·  \(events.count) 个负载片段").foregroundStyle(Color.subtle)
                Spacer()
                InsightLink(name: model.hintEnabled ? "进程提示已开" : "进程提示已关") { model.settings(.privacy) }
            }
            if events.isEmpty {
                EmptyInsight(title: "暂时没有高负载片段",
                    message: "CPU 连续 8 秒达到 80%，或系统报告内存压力、温度异常时，这里会标记前后各 30 秒的读数。", icon: "waveform.path")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(events) { event in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.reason.rawValue).font(.system(size: 14, weight: .semibold))
                                    Text(event.id, format: .dateTime.hour().minute().second()).foregroundStyle(Color.subtle)
                                }.frame(width: 145, alignment: .leading)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("CPU  " + Metric.cpu.value(event.peak) + "     内存  " + Metric.ram.value(event.maxMemory)
                                         + "     写入  " + Metric.write.value(event.disk))
                                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.86)
                                    SingleLineText(event.hint.map { "当时活跃  " + $0 } ?? "未记录进程")
                                        .foregroundStyle(Color.subtle)
                                }
                                Spacer()
                                EventStrip(event: event).frame(width: 157, height: 42)
                                if event.end > event.start {
                                    InsightLink(name: "回看") {
                                        model.review(from: event.start, to: event.end, title: event.reason.rawValue)
                                    }
                                }
                            }.frame(height: 76)
                            Color.separatorLine.frame(height: 1)
                        }
                    }.padding(.trailing, 10)
                }
            }
            Text("列出片段内的整机峰值。黄条标示触发时刻。进程只供排查，磁盘读数需要开启硬件采样。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
        }
    }
}

private struct BatteryPeriods: View {
    let model: Monitor
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 5) {
                ForEach([false, true], id: \.self) { sleeping in
                    let active = model.showRest == sleeping
                    Button {
                        withAnimation(model.reduce ? nil : .smooth(duration: 0.2)) { model.showRest = sleeping }
                    } label: {
                        Text(sleeping ? "睡眠前后" : "电池供电").fontWeight(.semibold)
                            .padding(.horizontal, 14).frame(height: 31)
                            .background(active ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 11))
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
                Spacer()
                Text(model.showRest ? "本次运行  ·  最多 12 段" : "最近 24 小时").foregroundStyle(Color.subtle)
                InsightLink(name: "充电记录") { model.openCharges() }
            }.frame(height: 33)
            Group {
                if model.showRest { RestCheck(model: model) }
                else { DischargePanel(model: model) }
            }.frame(width: 816, height: 290)
        }
    }
}

private struct RestCheck: View {
    let model: Monitor
    var body: some View {
        let log = model.restHistory.sessions
        VStack(alignment: .leading, spacing: 13) {
            if log.isEmpty {
                EmptyInsight(title: "等待一次完整睡眠",
                    message: "保持 Undula 运行，在电池供电时睡眠至少 1 分钟。唤醒后，若两端电量有效且没有上升，这里会显示差值。", icon: "moon.zzz")
            } else {
                ScrollView {
                    ForEach(log) { entry in
                        HStack(spacing: 16) {
                            Image(systemName: "moon.fill").frame(width: 38, height: 38)
                                .background(entry.flagged ? Color.sunny : Color.canvasBase, in: .circle)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.start, format: .dateTime.month().day().hour().minute()).fontWeight(.semibold)
                                Text("\(Int(entry.duration / 60)) 分钟").foregroundStyle(Color.subtle)
                            }.fixedSize()
                            VStack(alignment: .leading, spacing: 6) {
                                ChargeBand(entry: entry).frame(maxWidth: 196).frame(height: 18)
                                SingleLineText(entry.hint.map { "睡前活跃  " + $0 } ?? "无睡前进程提示")
                                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
                            }.frame(maxWidth: 205, alignment: .leading)
                            Spacer()
                            if entry.flagged { Text("掉电偏快").fontWeight(.semibold).fixedSize() }
                            Text(Metric.power.value(entry.from) + "  →  " + Metric.power.value(entry.to))
                                .monospacedDigit().fixedSize()
                            Text(String(format: "下降 %.1f 个百分点", entry.drop))
                                .monospacedDigit().fixedSize().frame(minWidth: 133, alignment: .trailing)
                        }.frame(height: 61).padding(.trailing, 10)
                        Color.separatorLine.frame(height: 1)
                    }
                }
            }
            Text("睡眠中不采样。至少 30 分钟、下降 3 个百分点且平均每小时下降 2 个百分点以上时标黄。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
        }
    }
}

private struct ChargeBand: View {
    let entry: RestHistory.Session
    var body: some View {
        Canvas { ctx, size in
            let bar = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6)
            ctx.clip(to: bar)
            ctx.fill(bar, with: .color(.separatorLine))
            for (percent, color) in [(entry.from, Color.sunny), (entry.to, Color.onSurface)] {
                ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width * percent / 100, height: size.height)), with: .color(color))
            }
            for i in 1..<20 {
                ctx.fill(Path(CGRect(x: size.width * CGFloat(i)/20, y: 0, width: 1, height: size.height)), with: .color(.white))
            }
        }.accessibilityHidden(true)
    }
}

private struct EventStrip: View {
    let event: LoadEvent
    var body: some View {
        Canvas { ctx, size in
            let n = event.trace.count
            guard n > 0 else { return }
            let step = size.width / CGFloat(n)
            let split = event.id.timeIntervalSince(event.start) / max(0.01, event.end.timeIntervalSince(event.start))
            let marker = Int((split * Double(n-1)).rounded())
            for (i, value) in event.trace.enumerated() {
                let height = max(2, size.height * (value ?? 0) / 100)
                let w = min(5, step * 0.77)
                let x = (CGFloat(i) + 0.5) * step - w/2
                let area = CGRect(x: x, y: size.height - height, width: w, height: height)
                ctx.fill(Path(roundedRect: area, cornerRadius: 2),
                         with: .color(abs(marker-i) <= n/32 ? .goldLine : value == nil ? .separatorLine : .onSurface))
            }
        }
        .accessibilityHidden(true).help("片段内的 CPU 占用，黄色标出触发时刻")
    }
}
