import SwiftUI

struct HardwareExtras: View {
    let sample: MachineSample?
    @State private var accessories: [AccessoryBattery]?
    private var sensors: SensorSummary { sample?.sensors ?? SensorSummary() }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                card("芯片热区", icon: "thermometer.medium") {
                    zoneRow("CPU", sensors.cpu)
                    zoneRow("GPU", sensors.gpu)
                    Text("热区数量与物理核心数无关，约每 5 秒更新。")
                        .font(.system(size: 12)).foregroundStyle(Color.subtle)
                }
                card("电池与供电", icon: "bolt.batteryblock") {
                    row("电池温度", Metric.temperature.value(sensors.batteryMean))
                    row("电池电压", sensors.batteryVolts.map { String(format: "%.2f V", $0) } ?? "—")
                    row("整机功率估算", Metric.watts.value(sample?.systemWatts))
                    row("循环次数", sample?.powerDetails.cycleCount.map { "\($0) 次" } ?? "—")
                }
            }
            HStack(spacing: 16) {
                card("外设电量", icon: "computermouse") {
                    if let accessories {
                        if accessories.isEmpty {
                            VStack(spacing: 13) {
                                HStack(spacing: 15) {
                                    Image(systemName: "keyboard")
                                    Image(systemName: "computermouse")
                                    Image(systemName: "trackpad")
                                }
                                .font(.system(size: 24, weight: .light)).foregroundStyle(Color.subtle)
                                Text("暂未检测到报告电量的外设").foregroundStyle(Color.subtle)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                VStack(spacing: 11) {
                                    ForEach(accessories) { accessory in
                                        HStack {
                                            SingleLineText(accessory.name)
                                            Spacer()
                                            ProgressView(value: Double(accessory.percent), total: 100)
                                                .tint(Color.sunny).frame(width: 120)
                                            Text("\(accessory.percent)%").font(.value(15))
                                                .frame(width: 52, alignment: .trailing)
                                        }
                                        .frame(height: 28)
                                    }
                                }
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                WorldClocks()
            }
        }
        .task {
            while !Task.isCancelled {
                let list = await Task.detached(priority: .utility) { AccessoryBattery.read() }.value
                if Task.isCancelled { return }
                accessories = list
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
            }
        }
    }
    private func card<Content: View>(_ title: String, icon: String, @ViewBuilder body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: icon).font(.system(size: 16, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                body()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: 426, height: 226).modifier(SurfaceStyle())
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.subtle)
            Spacer()
            Text(value).font(.value(15)).monospacedDigit()
        }
        .frame(maxHeight: .infinity)
    }
    private func zoneRow(_ name: String, _ data: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name).fontWeight(.semibold)
                if !data.isEmpty { Text("\(data.count) 个热区").foregroundStyle(Color.subtle) }
                Spacer()
                Text("均值  " + Metric.temperature.value(SensorSummary.mean(data)))
                Text("最高  " + Metric.temperature.value(data.max().map(Double.init)))
            }
            .font(.system(size: 12.5, weight: .medium)).monospacedDigit()
            GeometryReader { geo in
                Capsule().fill(Color.canvasBase)
                    .overlay(alignment: .leading) {
                        Capsule().fill(name == "CPU" ? Color.sunny : Color.onSurface)
                            .frame(width: geo.size.width * min(1, (SensorSummary.mean(data) ?? 0) / 110))
                    }
            }
            .frame(height: 9)
        }
        .frame(maxHeight: .infinity)
    }
}
