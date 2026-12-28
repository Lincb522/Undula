import SwiftUI

extension RunWatch.Finish {
    var title: String {
        switch self {
        case .exited: "进程已退出"
        case .timedOut: "已到等待上限"
        case .unavailable: "无法继续读取进程"
        }
    }
}

struct RunPanel: View {
    @Bindable var model: Monitor
    private var watch: RunWatch { model.runWatch }
    @State private var rows: [RunningTask] = []
    @State private var query = ""
    @State private var failed = false
    @State private var loading = true
    @State private var refresh = UUID()
    @State private var hovered: RunningID?
    @State private var appsOnly = false
    private var motion: Animation? { model.reduce ? nil : .snappy(duration: 0.24) }

    private var filtered: [RunningTask] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { (!appsOnly || $0.app != nil) && $0.matches(term) }
    }

    var body: some View {
        Group {
            if model.runHistoryVisible {
                history.onAppear { model.runFinished = false }
            } else if let process = watch.active, let start = watch.startedAt, let end = watch.deadline {
                WaitingDisplay(process: process, start: start, end: end, awake: watch.keepingAwake,
                               visible: model.windowVisible) {
                    withAnimation(motion) {
                        watch.stop()
                        refresh = UUID()
                    }
                }
            } else {
                HStack(spacing: 24) {
                    picker.frame(width: 416)
                    configuration
                }.task(id: refresh) { await load() }
            }
        }
        .animation(motion, value: watch.active?.id)
    }

    private func load() async {
        loading = true
        let reader = ProcessReader()
        do {
            let jobs = try await reader.read(developerInfo: false)
            try Task.checkCancellation()
            rows = Self.candidates(jobs)
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            rows = []
            failed = true
        }
        if let old = model.runTarget, WatchedProcess.current(pid: old.pid)?.id != old.id {
            model.runTarget = nil
            model.runSelectionLost = true
        }
        loading = false
    }

    static func candidates(_ jobs: [RunningTask]) -> [RunningTask] {
        jobs.filter { $0.uid == getuid() && $0.id.pid > 1 && $0.id.pid != getpid() && $0.id.seconds > 0 }
            .sorted {
                if ($0.app == nil) != ($1.app == nil) { return $0.app != nil }
                if $0.id.seconds != $1.id.seconds { return $0.id.seconds > $1.id.seconds }
                return $0.id.pid > $1.id.pid
            }
    }

    private var picker: some View {
        let jobs = filtered
        return VStack(spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                TextField("进程名或 PID", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 13).frame(height: 37).background(Color.canvasBase, in: .rect(cornerRadius: 12))
            HStack(spacing: 14) {
                ForEach([false, true], id: \.self) { only in
                    Button(only ? "应用" : "我的进程") { appsOnly = only }
                        .foregroundStyle(only == appsOnly ? Color.onSurface : Color.subtle)
                        .fontWeight(only == appsOnly ? .bold : .regular)
                        .accessibilityAddTraits(only == appsOnly ? .isSelected : [])
                }
                Text("\(jobs.count)").monospacedDigit().foregroundStyle(Color.subtle)
                Spacer()
                Button { refresh = UUID() } label: {
                    Label("刷新", systemImage: "arrow.clockwise").fontWeight(.medium)
                }.disabled(loading)
            }.padding(.horizontal, 5).frame(height: 23)
            if jobs.isEmpty {
                Text(failed ? "进程读取失败" : loading ? "正在读取进程" : "没有匹配的进程")
                    .foregroundStyle(Color.subtle).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(jobs) { row in rowButton(row) }
                    }.padding(.trailing, 12)
                }.id("\(query)\(appsOnly)").frame(maxHeight: .infinity)
            }
        }
    }

    private func rowButton(_ row: RunningTask) -> some View {
        let current = model.runTarget
        let selected = current?.pid == row.id.pid && current?.started == UInt64(row.id.seconds) * 1_000_000 + UInt64(row.id.microseconds)
        let name = row.app?.localizedName ?? row.name
        return Button {
            guard watch.active == nil else { return }
            let target = WatchedProcess.matching(row)
            withAnimation(motion) {
                watch.stop()
                model.runTarget = target
                model.runSelectionLost = target == nil
                model.runFinished = false
            }
        } label: {
            HStack(spacing: 11) {
                ProcessMark(task: row, size: 24)
                SingleLineText(name).font(.system(size: 13.5, weight: .semibold)).allowsHitTesting(false)
                Spacer(minLength: 0)
                Text(String(row.id.pid)).monospacedDigit().foregroundStyle(Color.subtle).fixedSize()
                ZStack {
                    Circle().strokeBorder(selected ? Color.onSurface : Color.separatorLine, lineWidth: 1.4)
                    if selected {
                        Circle().fill(Color.onSurface)
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    }
                }.frame(width: 16, height: 16)
            }
            .padding(.horizontal, 10).frame(height: 41)
            .background(selected ? Color.sunny.opacity(0.32) : hovered == row.id ? Color.canvasBase : .clear,
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }.onHover { hovered = $0 ? row.id : nil }
        .help(name + "  ·  PID " + String(row.id.pid)).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var configuration: some View {
        let target = model.runTarget
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                FinishMark().frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 5) {
                    SingleLineText(target?.name ?? "选择一个进程").font(.system(size: 18, weight: .bold))
                    Text(target.map { "PID  " + String($0.pid) } ?? "退出时弹出提醒")
                        .monospacedDigit().foregroundStyle(Color.subtle)
                }
                Spacer(minLength: 0)
            }
            Spacer()
            Text("最多等待").fontWeight(.semibold)
            HStack(spacing: 4) {
                ForEach([15, 60, 120, 480], id: \.self) { minute in
                    let current = model.runMinutes == minute
                    Button {
                        withAnimation(motion) { model.runMinutes = minute }
                    } label: {
                        Text(minute == 15 ? "15 分钟" : "\(minute / 60) 小时")
                            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(current ? Color.sunny : .white, in: .rect(cornerRadius: 10))
                    }.accessibilityAddTraits(current ? .isSelected : [])
                }
            }.padding(.top, 10)
            Spacer()
            HStack {
                Text("等待时防止自动睡眠").fontWeight(.semibold)
                Spacer()
                Toggle("等待时防止自动睡眠", isOn: $model.runAwake).toggleStyle(UndulaSwitch())
            }
            Text("屏幕仍可关闭，合盖后 Mac 可能睡眠。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
            Spacer()
            if let message = watch.message ?? (model.runSelectionLost ? "进程已退出或无法读取，请重新选择" : nil) {
                Text(message).font(.system(size: 12, weight: .medium)).fixedSize().padding(.bottom, 6)
            }
            Button {
                guard let target else { return }
                watch.start(target, minutes: model.runMinutes, keepAwake: model.runAwake)
                if watch.active != nil { model.runFinished = false }
            } label: {
                Label("开始等待", systemImage: "play.fill")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color.onSurface, in: .rect(cornerRadius: 13))
            }.disabled(target == nil).opacity(target == nil ? 0.42 : 1)
        }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvasBase, in: .rect(cornerRadius: 21))
    }

    private var history: some View {
        VStack(spacing: 12) {
            HStack {
                Text("等待记录").font(.system(size: 18, weight: .bold))
                Spacer()
                Text("仅本次运行  ·  最多 12 条").foregroundStyle(Color.subtle)
            }
            if watch.history.isEmpty {
                VStack(spacing: 15) {
                    FinishMark().frame(width: 70, height: 70)
                    Text("还没有等待记录").fontWeight(.medium)
                }.frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    ForEach(watch.history) { entry in
                        HStack(spacing: 15) {
                            Image(systemName: entry.reason == .exited ? "flag.checkered" : "clock")
                            SingleLineText(entry.process.name).fontWeight(.semibold)
                            Spacer(minLength: 0)
                            Group {
                                Text("PID " + String(entry.process.pid)).frame(width: 88, alignment: .leading)
                                Text(entry.startedAt, format: .dateTime.hour().minute().second())
                                Image(systemName: "arrow.right")
                                Text(entry.endedAt, format: .dateTime.hour().minute().second())
                            }.monospacedDigit().foregroundStyle(Color.subtle).fixedSize()
                            Text(entry.reason.title).fixedSize().fontWeight(.medium).frame(width: 130, alignment: .trailing)
                        }
                        .padding(.horizontal, 16).frame(height: 50)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 13)).padding(.trailing, 13)
                    }
                }
            }
        }
    }
}

private struct FinishMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 17).fill(Color.sunny)
            Image(systemName: "flag.checkered").font(.system(size: 28, weight: .semibold))
                .rotationEffect(.degrees(9))
        }.rotationEffect(.degrees(-6)).accessibilityHidden(true)
    }
}

private struct WaitingDisplay: View {
    let process: WatchedProcess
    let start: Date
    let end: Date
    let awake: Bool
    let visible: Bool
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 43) {
            TimelineView(.periodic(from: start, by: visible ? 1 : 3600)) { tick in
                let elapsed = max(0, tick.date.timeIntervalSince(start))
                let limit = max(1, end.timeIntervalSince(start))
                ZStack {
                    Canvas { context, size in
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)
                        for index in 0..<100 {
                            let angle = Double(index) * 2 * .pi / 100 - .pi / 2
                            let major = index.isMultiple(of: 5)
                            func at(_ radius: CGFloat) -> CGPoint {
                                CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                            }
                            var path = Path()
                            path.move(to: at(major ? 103 : 113))
                            path.addLine(to: at(126))
                            context.stroke(path, with: .color(Double(index)/100 < elapsed/limit ? .sunny :
                                major ? .onSurface : .separatorLine), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        }
                    }.accessibilityHidden(true)
                    VStack(spacing: 10) {
                        Image(systemName: "flag.checkered").font(.system(size: 22))
                        Text(String(format: "%02d:%02d:%02d", Int(elapsed)/3600, Int(elapsed)/60%60, Int(elapsed)%60))
                            .font(.value(32)).monospacedDigit()
                        Text("已等待").foregroundStyle(Color.subtle)
                    }
                }
            }.frame(width: 292, height: 292)
            VStack(alignment: .leading, spacing: 15) {
                SingleLineText(process.name).font(.system(size: 25, weight: .bold))
                Text("PID " + String(process.pid)).monospacedDigit().foregroundStyle(Color.subtle)
                Divider().padding(.vertical, 5)
                Label(awake ? "已阻止自动睡眠" : "跟随系统睡眠设置", systemImage: awake ? "sun.max" : "moon")
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    Text("最晚等到")
                    Text(end, format: .dateTime.month().day().hour().minute().second()).monospacedDigit()
                }
                Button(action: stop) {
                    Text("停止等待").fontWeight(.semibold).padding(.horizontal, 19).frame(height: 38)
                        .foregroundStyle(.white).background(Color.onSurface, in: .rect(cornerRadius: 12))
                }.help("仅停止等待，进程会继续运行").padding(.top, 8)
            }
        }.padding(.horizontal, 49)
    }
}
