import SwiftUI

enum MenuMetric: String, CaseIterable, Identifiable {
    case cpu, ram, gpu, temperature, download, upload, diskRead, diskWrite, battery, watts, keys, clicks
    var id: String { rawValue }
    var name: String {
        switch self {
        case .cpu: "CPU"
        case .ram: "内存"
        case .gpu: "GPU"
        case .temperature: "CPU 温度"
        case .download: "下载"
        case .upload: "上传"
        case .diskRead: "磁盘读取"
        case .diskWrite: "磁盘写入"
        case .battery: "电量"
        case .watts: "整机功率"
        case .keys: "今日按键"
        case .clicks: "今日点击"
        }
    }
    var needsHardware: Bool { [.gpu, .diskRead, .diskWrite].contains(self) }
    var isUsage: Bool { self == .keys || self == .clicks }
    func text(_ sample: MachineSample?, usage: UsageDay?) -> String {
        func rounded(_ n: Double?, _ unit: String) -> String {
            guard let n, n.isFinite else { return "—" }
            return String(format: "%.0f", n) + unit
        }
        func speed(_ mb: Double?) -> String {
            guard let mb, mb.isFinite else { return "—" }
            if mb >= 1000 { return String(format: "%.1fG", mb / 1000) }
            if mb >= 1 { return String(format: "%.1fM", mb) }
            return String(format: "%.0fK", mb * 1000)
        }
        switch self {
        case .cpu: return "CPU " + rounded(sample?.cpu, "%")
        case .ram:
            if let s = sample, let mem = s.memoryGB, s.totalGB > 0 {
                return "RAM " + rounded(mem * 100 / s.totalGB, "%")
            }
            return "RAM —"
        case .gpu: return "GPU " + rounded(sample?.hardware.gpuPercent, "%")
        case .temperature: return rounded(sample?.sensors.cpuMean, "°C")
        case .download: return "↓" + speed(sample?.downMB)
        case .upload: return "↑" + speed(sample?.upMB)
        case .diskRead: return "读 " + speed(sample?.hardware.readMB)
        case .diskWrite: return "写 " + speed(sample?.hardware.writeMB)
        case .battery: return "电 " + rounded(sample?.battery, "%")
        case .watts: return rounded(sample?.systemWatts, "W")
        case .keys: return "键 " + (usage.map { String($0.keys) } ?? "—")
        case .clicks: return "点 " + (usage.map { String($0.clicks) } ?? "—")
        }
    }
}

@MainActor @Observable final class MenuReadouts {
    private let defaults: UserDefaults
    private let key = "tray.readouts.v1"
    private(set) var chosen = [MenuMetric]()
    static let limit = 3
    @ObservationIgnored var changed: () -> Void = {}
    var style: TrayStyle {
        didSet {
            guard style != oldValue else { return }
            defaults.set(style.rawValue, forKey: "tray.style")
            changed()
        }
    }
    var requiresSampling: Bool { style.live || chosen.contains { !$0.isUsage } }
    var styleHelp: String {
        style.explanation + (style.live ? " 关闭主窗口后按后台间隔更新。" : "")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = TrayStyle(rawValue: defaults.string(forKey: "tray.style") ?? "") ?? .beat
        for name in defaults.stringArray(forKey: key) ?? [] {
            if let item = MenuMetric(rawValue: name), !chosen.contains(item), chosen.count < Self.limit {
                chosen.append(item)
            }
        }
    }
    func toggle(_ item: MenuMetric) {
        if chosen.contains(item) {
            chosen.removeAll { $0 == item }
        } else if chosen.count < Self.limit {
            chosen.append(item)
        }
        defaults.set(chosen.map(\.rawValue), forKey: key)
        changed()
    }
    func title(sample: MachineSample?, usage: UsageDay?) -> String {
        chosen.map { $0.text(sample, usage: usage) }.joined(separator: "   ")
    }
}

struct ReadoutOptions: View {
    let model: Monitor
    private var items: MenuReadouts { model.readouts }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("菜单栏图标").font(.system(size: 21, weight: .bold))
                Spacer()
                Button {
                    model.action(.status)
                } label: {
                    Label("查看状态小窗  ⌘4", systemImage: "menubar.rectangle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 31)
                        .background(Color.sunny, in: .rect(cornerRadius: 10))
                }.buttonStyle(SoftPress())
            }
            TrayStylePicker(model: model, selection: items.style)
            Text(items.styleHelp).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            HStack(spacing: 7) {
                Text("菜单栏预览").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                Spacer()
                Image(nsImage: TrayGlyph(items.style, history: model.history).image()).renderingMode(.template)
                Text(items.title(sample: model.latest, usage: model.usage.enabled ? model.usage.today : nil))
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(Color.canvasBase, in: .rect(cornerRadius: 12))
            HStack {
                Text("图标旁的读数").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(items.chosen.count) / \(MenuReadouts.limit)").font(.value(13)).foregroundStyle(Color.subtle)
            }
            .padding(.top, 3)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(MenuMetric.allCases) { item in
                    let order = items.chosen.firstIndex(of: item)
                    let inactive = order == nil && items.chosen.count >= MenuReadouts.limit
                    Button {
                        withAnimation(model.reduce ? nil : .snappy(duration: 0.23)) { items.toggle(item) }
                    } label: {
                        HStack(spacing: 5) {
                            if let order {
                                Text(String(order + 1)).font(.value(11)).frame(width: 16, height: 16)
                                    .background(Color.sunny, in: Circle()).foregroundStyle(Color.onSurface)
                            }
                            Text(item.name).font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(order == nil ? Color.onSurface : .white)
                        .frame(maxWidth: .infinity, minHeight: 35)
                        .background(order == nil ? Color.canvasBase : Color.onSurface, in: .rect(cornerRadius: 10))
                        .opacity(inactive ? 0.43 : 1)
                    }
                    .buttonStyle(SoftPress()).disabled(inactive)
                    .accessibilityAddTraits(order == nil ? [] : .isSelected)
                }
            }
            Text("单击查看状态，右键打开菜单。读数按选择顺序排列，全部取消后只显示图标。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
            if !model.usage.enabled && items.chosen.contains(where: \.isUsage) {
                Text("开启键鼠统计后才会显示今日次数。").font(.system(size: 12, weight: .medium))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.9)
        .frame(maxWidth: .infinity).foregroundStyle(Color.onSurface)
    }
}
