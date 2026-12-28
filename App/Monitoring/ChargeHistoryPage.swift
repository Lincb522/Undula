import SwiftUI

// Compact dates on the 250 pt history list must remain unambiguous even
// with a long localized AM/PM symbol. Always include both sides of midnight.
enum ChargeClock {
    static func time(_ date: Date, seconds: Bool = true, calendar: Calendar = .autoupdatingCurrent) -> String {
        let clock = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hm = String(format: "%02d:%02d", clock.hour ?? 0, clock.minute ?? 0)
        return seconds ? hm + String(format: ":%02d", clock.second ?? 0) : hm
    }

    static func stamp(_ date: Date, seconds: Bool = false) -> String {
        let day = Calendar.autoupdatingCurrent.dateComponents([.month, .day], from: date)
        return "\(day.month ?? 1)月\(day.day ?? 1)日 " + time(date, seconds: seconds)
    }
}

struct ChargeStatus: Equatable {
    let percent: Int?
    let onAC: Bool?
    let charging: Bool
    let adapter: Int?
    let watts: Double?

    init(_ reading: PowerReading?) {
        percent = reading?.percentage.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil }
        charging = reading?.isCharging == true
        onAC = reading?.externalPower
        adapter = reading?.adapterWatts
        watts = charging ? reading?.chargingWatts : nil
    }

    func description(target: Int) -> String? {
        if charging { return "正在充电" }
        guard onAC == true, let percent else { return nil }
        if percent == 100 { return "已充满" }
        if percent == target { return "已达充电上限" }
        return nil
    }
}

struct ChargeLink: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill").font(.system(size: 11, weight: .bold))
                Text("充电记录")
            }
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 11).frame(height: 32)
            .background(Color.sunny, in: .rect(cornerRadius: 11))
        }
        .fixedSize().buttonStyle(SoftPress()).help("查看充电记录  ⇧⌘B")
    }
}

struct ChargeHistoryPage: View {
    let journal: ChargeJournal
    let power: ChargeStatus
    let back: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var selection: UUID?
    @State private var deleteID: UUID?
    @State private var confirmClear = false

    private var selected: ChargeSession? {
        if let selection {
            if journal.current?.id == selection { return journal.current }
            if let match = journal.history.first(where: { $0.id == selection }) { return match }
        }
        return journal.current ?? journal.history.first
    }

    var body: some View {
        let session = selected
        VStack(spacing: 16) {
            ChargeToolbar(journal: journal, power: power, back: back, clear: { confirmClear = true })
            HStack(spacing: 16) {
                ChargeList(journal: journal, selectedID: session?.id) { id in
                    withAnimation(reduce ? nil : .smooth(duration: 0.19)) { selection = id }
                }
                .frame(width: 278, height: 378).background(CleanupSurface())
                ZStack {
                    if let session {
                        ChargeDetail(record: session) { deleteID = session.id }
                            .id(session.id)
                            .transition(.opacity)
                    } else {
                        ChargePlaceholder(journal: journal, power: power)
                    }
                }
                .padding(.horizontal, 26).frame(width: 574, height: 378)
                .background(CleanupSurface())
            }
        }
        .frame(width: 868, height: 468)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.82)
        .foregroundStyle(Color.onSurface).buttonStyle(SoftPress())
        .alert("删除这次充电记录？", isPresented: Binding(get: { deleteID != nil }, set: { if !$0 { deleteID = nil } }),
               presenting: deleteID) { id in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { journal.remove(id); selection = nil }
        }
        .alert("清空充电记录？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { journal.clear(); selection = nil }
        } message: {
            Text("删除 Undula 保存的全部充电记录，包括正在记录的部分。系统电源日志会保留。")
        }
    }
}

private struct ChargeToolbar: View {
    let journal: ChargeJournal
    let power: ChargeStatus
    let back: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32).background(Color.canvasBase, in: .circle)
            }
            .keyboardShortcut(.cancelAction).accessibilityLabel("返回耗电").help("返回耗电")
            Text("充电记录").font(.system(size: 21, weight: .bold)).fixedSize()
            if !journal.enabled {
                Text("记录已暂停").foregroundStyle(Color.subtle).fixedSize()
            }
            Spacer()
            if let percent = power.percent {
                HStack(spacing: 7) {
                    Image(systemName: power.charging ? "battery.100percent.bolt" : "battery.75percent")
                        .font(.system(size: 18))
                    Text("\(percent)%").font(.value(16)).monospacedDigit()
                    if let watts = power.watts {
                        Text("充入 " + watts.formatted(.number.precision(.fractionLength(1))) + " W")
                            .monospacedDigit()
                    } else {
                        Text(power.description(target: journal.targetPercent)
                             ?? (power.onAC == true ? "外接电源" : power.onAC == false ? "电池供电" : "状态未知"))
                    }
                }
            }
            if let adapter = power.adapter {
                Text("\(adapter) W 适配器").foregroundStyle(Color.subtle)
                    .help("适配器标称功率。电池实际充电功率随使用情况变化。")
            }
            Color.separatorLine.frame(width: 1, height: 20).padding(.horizontal, 4)
            Menu {
                ForEach(ChargeJournal.targets, id: \.self) { item in
                    Button { journal.setTarget(item) } label: {
                        if item == journal.targetPercent { Label("\(item)%", systemImage: "checkmark") }
                        else { Text("\(item)%") }
                    }
                }
                Divider()
                Text("仅影响记录，不更改 Mac 充电设置")
            } label: {
                Text("上限 \(journal.targetPercent)%")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("达到上限并停止充电时结束本次记录。不会修改 Mac 的充电设置。")
            Menu {
                Button(journal.enabled ? "暂停自动记录" : "恢复自动记录") { journal.setEnabled(!journal.enabled) }
                Divider()
                Button("清空充电记录", role: .destructive, action: clear)
                    .disabled(journal.history.isEmpty && journal.current == nil && !journal.importing)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 18, weight: .medium))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理充电记录")
        }
        .padding(.horizontal, 22).frame(width: 868, height: 74).background(CleanupSurface())
    }
}

private struct ChargeList: View {
    let journal: ChargeJournal
    let selectedID: UUID?
    let select: (UUID) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("最近充电").font(.system(size: 15, weight: .semibold))
                Text("\(journal.history.count + (journal.current == nil ? 0 : 1))")
                    .foregroundStyle(Color.subtle).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 9).frame(height: 37)
            ScrollView {
                LazyVStack(spacing: 5) {
                    if let now = journal.current {
                        ChargeRow(record: now, selected: now.id == selectedID, select: select)
                    }
                    ForEach(journal.history) { row in
                        ChargeRow(record: row, selected: row.id == selectedID, select: select)
                    }
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .overlay {
                if journal.history.isEmpty && journal.current == nil {
                    VStack(spacing: 9) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 23))
                        Text("暂无充电记录")
                    }.foregroundStyle(Color.subtle)
                }
            }
            Color.separatorLine.frame(height: 1).padding(.vertical, 10)
            Button { journal.importRecent() } label: {
                HStack(spacing: 6) {
                    if journal.importing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "clock.arrow.circlepath") }
                    Text(journal.importing ? "正在读取电源日志" : "补录近 48 小时")
                }
                .font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 34)
                .background(Color.canvasBase, in: .rect(cornerRadius: 11))
            }
            .disabled(journal.importing)
            .help("从 macOS 电源日志补录有电量上升的片段，自动跳过重复时间段。")
            SingleLineText(journal.notice ?? "只保存在本机，最多 100 条", alignment: .center)
                .font(.system(size: 11.5)).foregroundStyle(Color.subtle).frame(height: 23)
                .help(journal.notice ?? "历史最多保留最近 100 次充电")
        }
        .padding(.top, 11).padding(.horizontal, 14).padding(.bottom, 9)
    }
}

private struct ChargeRow: View {
    let record: ChargeSession
    let selected: Bool
    let select: (UUID) -> Void
    var body: some View {
        Button { select(record.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: record.isImported ? "clock" : record.finish == .live ? "bolt.fill" : "bolt")
                    .font(.system(size: 14, weight: .semibold)).frame(width: 28, height: 28)
                    .foregroundStyle(Color.onSurface)
                    .background(selected ? Color.sunny : Color.canvasBase, in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(record.startPercent.formatted() + "%")
                        Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                        Text(record.endPercent.formatted() + "%")
                    }.font(.value(15)).monospacedDigit()
                    Text(ChargeClock.stamp(record.start)).monospacedDigit()
                        .foregroundStyle(selected ? Color.white.opacity(0.78) : Color.subtle)
                        .font(.system(size: 11.5, weight: .medium))
                }
                Spacer(minLength: 0)
                Text(record.finish == .live ? (record.isCharging ? "充电中" : "暂停中") :
                     record.isImported ? "补录" : record.finish == .target && record.endPercent == record.target ? "已达上限" : "已结束")
                    .font(.system(size: 11.5, weight: .semibold)).fixedSize()
                    .foregroundStyle(selected ? Color.white : Color.subtle)
            }
            .padding(.horizontal, 10).frame(height: 58)
            .foregroundStyle(selected ? Color.white : Color.onSurface)
            .background(selected ? Color.onSurface : .clear, in: .rect(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ChargePlaceholder: View {
    let journal: ChargeJournal
    let power: ChargeStatus
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "bolt.fill").font(.system(size: 26))
                .frame(width: 58, height: 58).background(Color.sunny, in: .rect(cornerRadius: 18))
            Text(power.description(target: journal.targetPercent) ?? (journal.enabled ? "等待充电" : "记录已暂停"))
                .font(.system(size: 22, weight: .bold))
            if let percent = power.percent {
                ChargeStrip(from: percent, to: percent, target: journal.targetPercent)
                    .frame(width: 355, height: 46)
            }
            Text(journal.enabled ? "下次充电会自动记录，也可以从左侧补录。" : "在右上角菜单中恢复自动记录。")
                .foregroundStyle(Color.subtle)
        }
    }
}
