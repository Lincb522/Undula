import SwiftUI

/// Stable selection by record identity even when another session completes or a record is deleted.
struct RecordSelection {
    var a: UUID?
    var b: UUID?

    func resolved(in records: [PerformanceRecord]) -> (PerformanceRecord, PerformanceRecord)? {
        guard records.count > 1 else { return nil }
        let left = records.first { $0.id == a }
        let right =
            records.first { $0.id == b && $0.id != left?.id }
            ?? records.first { $0.id != left?.id }
        guard let right, let baseline = left ?? records.first(where: { $0.id != right.id }) else { return nil }
        return (baseline, right)
    }
}

private enum ComparisonSection: String, CaseIterable {
    case load = "负载"
    case power = "能耗"
    case traffic = "传输"

    var fields: [ComparisonField] {
        switch self {
        case .load: [.meanCPU, .cpu, .gpu, .memory, .temperature]
        case .power: [.systemW, .systemWh, .batteryW, .batteryWh]
        case .traffic: [.read, .write, .down, .up]
        }
    }
    var note: String {
        switch self {
        case .load: "CPU 均值按有效样本计算。占用率差值用百分点表示。"
        case .power: "整机功率为估算值。接通电源时可能没有电池放电数据。"
        case .traffic: "按有效时段累加传输量，时长不同会影响总量。"
        }
    }
}

enum ComparisonField: String {
    case meanCPU = "CPU 均值"
    case cpu = "CPU 峰值"
    case gpu = "GPU 峰值"
    case memory = "内存峰值"
    case temperature = "CPU 最高温"
    case systemW = "整机平均功率"
    case systemWh = "整机用电量"
    case batteryW = "电池平均放电功率"
    case batteryWh = "电池放电量"
    case read = "磁盘读取"
    case write = "磁盘写入"
    case down = "网络下载"
    case up = "网络上传"

    private func transfer(_ r: PerformanceRecord) -> RecordedTransfer? {
        switch self {
        case .read: r.metrics?.diskRead
        case .write: r.metrics?.diskWritten
        case .down: r.metrics?.downloaded
        case .up: r.metrics?.uploaded
        default: nil
        }
    }

    private func energy(_ r: PerformanceRecord) -> RecordedEnergy? {
        switch self {
        case .systemW, .systemWh: r.systemEnergy
        case .batteryW, .batteryWh: r.batteryEnergy
        default: nil
        }
    }

    func value(_ r: PerformanceRecord) -> Double? {
        switch self {
        case .meanCPU: return r.metrics?.cpuMean
        case .cpu: return r.cpu
        case .gpu: return r.metrics?.gpuPeak
        case .memory: return r.ram
        case .temperature: return r.metrics?.hottestCPU.map(Double.init)
        case .systemW, .batteryW:
            guard let power = energy(r), power.seconds > 0 else { return nil }
            return power.joules / power.seconds
        case .systemWh, .batteryWh: return energy(r)?.wh
        default: return transfer(r)?.total
        }
    }

    func detail(_ r: PerformanceRecord) -> String? {
        if self == .meanCPU, let count = r.metrics?.cpuSamples { return "\(count) 个样本" }
        guard let seconds = energy(r)?.seconds ?? transfer(r)?.seconds, seconds > 0 else { return nil }
        return "有效 " + comparisonTime(seconds)
    }

    func text(_ n: Double?, change: Bool = false) -> String {
        guard let n, n.isFinite else { return "—" }
        let (scale, digits, unit): (Double, Int, String)
        switch self {
        case .cpu, .gpu, .meanCPU: (scale, digits, unit) = (1, 1, change ? " 个百分点" : "%")
        case .memory: (scale, digits, unit) = (1, 2, " GB")
        case .temperature: (scale, digits, unit) = (1, 0, " °C")
        case .systemW, .batteryW: (scale, digits, unit) = (1, 1, " W")
        case .systemWh, .batteryWh: (scale, digits, unit) = (1, 3, " Wh")
        default:
            if abs(n) >= 1000 {
                (scale, digits, unit) = (1000, 2, " GB")
            } else if abs(n) < 1 && n != 0 {
                (scale, digits, unit) = (0.001, 1, " KB")
            } else {
                (scale, digits, unit) = (1, 1, " MB")
            }
        }
        let result = String(format: "%.*f", digits, abs(n / scale))
        if change && (Double(result) ?? 0) == 0 { return "持平" }
        let sign = change ? (n >= 0 ? "+" : "−") : ""
        return sign + result + unit
    }
}

private func comparisonTime(_ seconds: Double) -> String {
    if seconds > 0 && seconds < 1 { return "不足 1 秒" }
    let s = Int(min(max(0, seconds), 86400))
    if s < 60 { return "\(s) 秒" }
    return "\(s / 60) 分 " + String(format: "%02d 秒", s % 60)
}

private struct ComparisonLine: View {
    let field: ComparisonField
    let a: PerformanceRecord
    let b: PerformanceRecord

    var body: some View {
        let x = field.value(a)
        let y = field.value(b)
        let ceiling = max(x ?? 0, y ?? 0)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(field.rawValue).font(.system(size: 13.5, weight: .semibold))
                VStack(alignment: .leading, spacing: 4) {
                    bar(x, ceiling: ceiling, fill: .onSurface)
                    bar(y, ceiling: ceiling, fill: .sunny)
                }
                .frame(width: 130).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            column(a, value: x)
            column(b, value: y)
            Text(field.text(x.flatMap { first in y.map { $0 - first } }, change: true))
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 118, alignment: .trailing)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.74)
    }
    private func column(_ r: PerformanceRecord, value: Double?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(field.text(value)).font(.value(17))
            if let detail = field.detail(r) {
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.subtle)
            }
        }
        .frame(width: 107, alignment: .trailing)
    }
    private func bar(_ n: Double?, ceiling: Double, fill: Color) -> some View {
        Capsule().fill(Color.canvasBase)
            .overlay(alignment: .leading) {
                Capsule().fill(fill)
                    .frame(width: ceiling > 0 ? 130 * (n ?? 0) / ceiling : 0)
            }
            .frame(height: 5)
    }
}

struct RecordCompare: View {
    let model: Monitor
    var instant: [PerformanceRecord]? = nil
    @State private var selection = RecordSelection()
    @State private var section = ComparisonSection.load
    @State private var choosingA = false
    @State private var choosingB = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var records: [PerformanceRecord] { instant ?? model.recorder.recent.filter { $0.samples > 0 } }

    var body: some View {
        Group {
            if let (a, b) = selection.resolved(in: records) {
                HStack(spacing: 16) {
                    choices(a, b)
                    table(a, b)
                }
            } else {
                guide(records.first)
            }
        }
        .frame(width: 868, height: 468)
        .foregroundStyle(Color.onSurface)
        .buttonStyle(SoftPress())
    }

    private func guide(_ first: PerformanceRecord?) -> some View {
        VStack(spacing: 14) {
            HStack(alignment: .bottom, spacing: 14) {
                ForEach([32.0, 65, 46, 72, 42], id: \.self) { height in
                    HStack(alignment: .bottom, spacing: 4) {
                        Capsule().fill(Color.onSurface).frame(width: 12, height: height)
                        Capsule().fill(Color.sunny).frame(width: 12, height: 94 - height)
                    }
                }
            }
            .padding(.bottom, 14).accessibilityHidden(true)
            Text(first == nil ? "对比两次性能记录" : "再保存一份记录就能对比")
                .font(.system(size: 21, weight: .bold))
            if let first {
                SingleLineText("已有一份记录  ·  " + title(first), alignment: .center).font(.system(size: 14, weight: .medium))
                    .lineLimit(1).frame(maxWidth: 540)
            }
            Text("分别记录两次编译，看看 CPU、内存、耗电和磁盘读写有何变化。")
                .font(.system(size: 13)).foregroundStyle(Color.subtle)
            Button {
                model.showRecord = true
            } label: {
                Label(model.start == nil ? "新建性能记录" : "查看正在进行的记录", systemImage: "record.circle")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 23).frame(height: 40)
                    .background(Color.onSurface, in: .rect(cornerRadius: 12))
            }
            .padding(.top, 12)
        }
        .frame(width: 868, height: 468).modifier(SurfaceStyle())
    }

    private func choices(_ a: PerformanceRecord, _ b: PerformanceRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(instant == nil ? "记录对比" : "前后对比").font(.system(size: 17, weight: .bold))
                Spacer()
                Button {
                    withAnimation(reduce ? nil : .smooth(duration: 0.2)) {
                        selection = RecordSelection(a: b.id, b: a.id)
                    }
                } label: {
                    Label("互换", systemImage: "arrow.up.arrow.down")
                        .font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 11)
                        .frame(height: 30).background(Color.canvasBase, in: .rect(cornerRadius: 10))
                }
            }
            Spacer()
            picker(a, other: b, baseline: true)
            Spacer()
            Rectangle().fill(Color.separatorLine).frame(height: 1)
            Spacer()
            picker(b, other: a, baseline: false)
            Spacer()
        }
        .padding(.horizontal, 22).padding(.top, 22)
        .frame(width: 282, height: 468).modifier(SurfaceStyle())
    }

    private func title(_ r: PerformanceRecord) -> String {
        if let label = r.label, !label.isEmpty { return label }
        return "性能记录"
    }
    private func date(_ r: PerformanceRecord) -> String {
        r.start.formatted(.dateTime.month().day().hour().minute().second())
    }
    private func duration(_ r: PerformanceRecord) -> String {
        comparisonTime((r.finish ?? r.deadline).timeIntervalSince(r.start))
    }
    private func picker(_ record: PerformanceRecord, other: PerformanceRecord, baseline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let open = baseline ? $choosingA : $choosingB
            Button {
                open.wrappedValue.toggle()
            } label: {
                HStack(spacing: 9) {
                    Text(baseline ? "A" : "B").font(.value(15))
                        .foregroundStyle(baseline ? .white : Color.onSurface)
                        .frame(width: 27, height: 27)
                        .background(baseline ? Color.onSurface : Color.sunny, in: Circle())
                    SingleLineText(title(record)).font(.system(size: 15, weight: .semibold)).allowsHitTesting(false)
                    Spacer(minLength: 0)
                    if instant == nil {
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                }
                .frame(height: 32).contentShape(Rectangle())
            }
            .disabled(instant != nil).help(title(record) + (instant == nil ? " · 选择记录" : " · 以游标为界对比"))
            .accessibilityLabel((baseline ? "记录 A，" : "记录 B，") + title(record))
            .popover(isPresented: open, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(baseline ? "选择记录 A" : "选择记录 B")
                        .font(.system(size: 15, weight: .semibold)).padding(.leading, 10)
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(records) { item in
                                let current = item.id == record.id
                                let used = item.id == other.id
                                Button {
                                    if !current {
                                        selection =
                                            baseline
                                            ? RecordSelection(a: item.id, b: other.id)
                                            : RecordSelection(a: other.id, b: item.id)
                                    }
                                    open.wrappedValue = false
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            SingleLineText(title(item)).font(.system(size: 13, weight: .semibold)).allowsHitTesting(false)
                                            SingleLineText(date(item) + "  ·  " + duration(item)).allowsHitTesting(false)
                                                .font(.system(size: 12)).foregroundStyle(Color.subtle)
                                        }
                                        Spacer()
                                        if current { Image(systemName: "checkmark") }
                                        if used { Text(baseline ? "已选为 B" : "已选为 A").font(.caption).fixedSize() }
                                    }
                                    .padding(.horizontal, 10).frame(height: 52)
                                    .opacity(used ? 0.5 : 1)
                                    .background(
                                        current ? Color.canvasBase : Color.clear, in: .rect(cornerRadius: 12))
                                }
                                .buttonStyle(QuietButton()).disabled(used)
                                .help(title(item) + " · " + date(item) + " · " + duration(item))
                            }
                        }
                    }
                    .frame(height: min(CGFloat(records.count) * 55, 295))
                }
                .foregroundStyle(Color.onSurface).lineLimit(1)
                .padding(14).frame(width: 340).background(Color.cardBase)
            }
            Text(date(record)).font(.value(16)).monospacedDigit()
            Text(duration(record) + "  ·  " + String(record.samples) + " 个采样点")
                .font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            if instant != nil, let finish = record.finish {
                Text("至 " + finish.formatted(.dateTime.hour().minute().second())).font(.system(size: 12))
                    .foregroundStyle(Color.subtle).frame(height: 24)
            } else if let finish = record.finish, model.canReview(from: record.start, to: finish) {
                Button {
                    model.review(from: record.start, to: finish, title: title(record))
                } label: {
                    Label("回看负载", systemImage: "waveform.path.ecg").font(.system(size: 12.5, weight: .semibold))
                        .frame(height: 24)
                }
            } else {
                Text("仅保留摘要").font(.system(size: 12)).foregroundStyle(Color.subtle).frame(height: 24)
            }
        }
    }

    private func table(_ a: PerformanceRecord, _ b: PerformanceRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 1) {
                    ForEach(ComparisonSection.allCases, id: \.self) { item in
                        Button {
                            withAnimation(reduce ? nil : .easeOut(duration: 0.16)) { section = item }
                        } label: {
                            Text(item.rawValue).font(.system(size: 13, weight: .semibold))
                                .frame(width: 58, height: 29)
                                .background(section == item ? Color.white : Color.clear, in: .rect(cornerRadius: 9))
                                .foregroundStyle(section == item ? Color.onSurface : Color.subtle)
                        }
                        .accessibilityAddTraits(item == section ? .isSelected : [])
                    }
                }
                .padding(3).background(Color.canvasBase, in: .rect(cornerRadius: 12))
                Spacer()
                Text("B 相对 A 的变化").font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            }
            HStack(spacing: 8) {
                Text("指标").frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Circle().fill(Color.onSurface).frame(width: 8, height: 8)
                    Text("A")
                }
                .frame(width: 107, alignment: .trailing)
                HStack(spacing: 6) {
                    Circle().fill(Color.sunny).frame(width: 8, height: 8)
                    Text("B")
                }
                .frame(width: 107, alignment: .trailing)
                Text("差值").frame(width: 118, alignment: .trailing)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.subtle)
            .padding(.top, 18).padding(.bottom, 9)
            ForEach(section.fields, id: \.self) { field in
                Rectangle().fill(Color.separatorLine).frame(height: 1)
                ComparisonLine(field: field, a: a, b: b)
                    .frame(maxHeight: .infinity)
            }
            Text(section.note).font(.system(size: 12)).foregroundStyle(Color.subtle)
                .padding(.top, 8)
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: 570, height: 468).modifier(SurfaceStyle())
    }
}
