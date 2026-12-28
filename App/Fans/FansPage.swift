import SwiftUI

struct FansPage: View {
    @Bindable var center: FanCenter
    let windowVisible: Bool
    @State private var index = 0
    private struct Request {
        let rpm: Int
        let minutes: FanDuration
    }
    @State private var pending: Request?
    @State private var guide = false
    @State private var confirmRemoval = false
    @State private var managed = false

    var body: some View {
        HStack(spacing: 16) {
            monitor
                .lineLimit(1)
                .padding(25).frame(width: 396, height: 468)
                .background(FanSurface())
            Group {
                if needsCheck { diagnostics } else { controls }
            }
            .lineLimit(1)
            .padding(26).frame(width: 456, height: 468)
            .background(FanSurface())
        }
        .frame(width: 868, height: 468)
        .font(.system(size: 13)).foregroundStyle(Color.onSurface)
        .tint(.onSurface).buttonStyle(SoftPress())
        .environment(\.colorScheme, .light)
        .onAppear {
            center.show(windowVisible)
            if !windowVisible { center.refresh() }
        }
        .onChange(of: windowVisible) { center.show(windowVisible) }
        .onDisappear { center.show(false) }
        .onChange(of: center.issue, initial: true) { managed = FanService.managed() }
        .onChange(of: center.managingService) {
            if !center.managingService { managed = FanService.managed() }
        }
        .alert("移除风扇服务？", isPresented: $confirmRemoval) {
            Button("取消", role: .cancel) {}
            Button("移除服务", role: .destructive) { manage(.remove) }
        } message: {
            Text("只移除 Undula 安装的 MacFanPro 后台服务。转速仍可查看。")
        }
        .alert(
            "确认调整全部风扇？",
            isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending
        ) { request in
            Button("取消", role: .cancel) {}
            Button("锁定 \(request.rpm) RPM") { center.lock(rpm: request.rpm, minutes: request.minutes) }
        } message: { request in
            let length = request.minutes == .continuous
                ? "持续运行，直到手动恢复自动。"
                : "运行 \(request.minutes.rawValue) 分钟。"
            Text("全部风扇将以 \(request.rpm) RPM \(length)退出 Undula、休眠、温度异常或监护中断时会请求恢复自动。")
        }
    }

    private func manage(_ action: FanService.Action) {
        guide = false
        center.manageService { await FanService.run(action) }
    }

    private var thermalText: String {
        switch center.thermal {
        case .nominal: "热状态正常"
        case .fair: "热负载略高"
        case .serious: "热负载较高"
        case .critical: "热状态临界"
        @unknown default: "热状态未知"
        }
    }

    private var monitor: some View {
        let fans = center.probe.fans
        let current = fans.first(where: { $0.id == index }) ?? fans.first
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if fans.count > 1 {
                    Menu {
                        ForEach(fans) { fan in
                            Button("风扇 \(fan.id + 1)") { index = fan.id }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("风扇 \((current?.id ?? 0) + 1)").font(.system(size: 17, weight: .semibold))
                            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                } else {
                    Text("实时转速").font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                Text(thermalText).foregroundStyle(Color.subtle)
                Button {
                    center.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30).background(Color.canvasBase, in: Circle())
                }
                .help("重新检测风扇").accessibilityLabel("重新检测风扇")
            }
            Spacer()
            Rotor(rpm: current?.rpm ?? 0, visible: windowVisible)
                .frame(width: 174, height: 174).accessibilityHidden(true)
            Spacer()
            if let fan = current {
                HStack(alignment: .lastTextBaseline, spacing: 7) {
                    Text(fan.rpm.map(String.init) ?? "—")
                        .font(.value(53)).kerning(-1.6)
                    Text("RPM").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.subtle)
                }
                .fixedSize()
                Text(fan.source.rawValue + (fan.rpm == 0 ? "  ·  已停转" : fan.rpm == nil ? "  ·  读数缺失" : ""))
                    .foregroundStyle(Color.subtle).padding(.top, 4)
            } else {
                switch center.probe {
                case .reading: Text("正在检测风扇")
                case .fanless: Text("这台 Mac 未检测到风扇")
                default: Text("无法读取风扇，请重新检测")
                }
            }
            Spacer()
            Color.separatorLine.frame(height: 1)
            HStack(spacing: 0) {
                number("目标转速", current?.target)
                Color.separatorLine.frame(width: 1, height: 28)
                number("运转下限", current?.minimum)
                Color.separatorLine.frame(width: 1, height: 28)
                number("最高转速", current?.maximum)
            }
            .padding(.top, 19)
        }
    }

    private func number(_ title: String, _ reading: Int?) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.subtle)
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                Text(reading.map(String.init) ?? "—").font(.value(19))
                Text("RPM").font(.system(size: 10)).foregroundStyle(Color.subtle)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var needsCheck: Bool {
        if center.isActive || center.restoring { return false }
        if center.recoveryUnconfirmed || center.limits == nil { return true }
        // Keep the controls available before installation so a target can be chosen.
        return center.issue != nil && center.issue != .missing && !(center.issue == .offline && managed)
    }

    private var hardwareStatus: String {
        switch center.probe {
        case .reading: return "正在读取"
        case .unavailable: return "未能读取"
        case .fanless: return "未检测到风扇"
        case .available(let fans):
            if fans.contains(where: { $0.source == .manual }) { return "已有手动控制" }
            if fans.contains(where: { $0.source == .unknown }) { return "控制来源未知" }
            guard let range = center.limits else { return "转速范围不可用" }
            return "\(fans.count) 个风扇 · \(String(range.lowerBound))–\(String(range.upperBound)) RPM"
        }
    }

    private var serviceStatus: String {
        guard center.confirmedAt != nil else { return "检测中" }
        switch center.issue {
        case .missing: return "未安装"
        case .incomplete: return "安装不完整"
        case .identity: return "身份核验失败"
        case .incompatible: return "版本不匹配"
        case .owner: return "其他账户"
        case .offline: return "未连接"
        case .menu: return "菜单栏应用运行中"
        case .refused: return "服务拒绝请求"
        case .occupied: return "已被占用"
        case .helper: return "缺少内置监护进程"
        case .thermal, .temperatureMissing, nil: return "已连接"
        }
    }

    private var temperatureStatus: String {
        if center.issue == .temperatureMissing { return "温度缺失" }
        if center.issue == .thermal || center.thermal != .nominal { return "热负载过高" }
        return center.issue == nil && center.limits != nil && center.confirmedAt != nil ? "等待复核" : "待检测"
    }

    private var guidance: String {
        if center.recoveryUnconfirmed { return "还没确认风扇已恢复自动，请检查转速和后台服务。" }
        switch center.probe {
        case .reading: return "正在读取风扇"
        case .unavailable: return "没有读到转速，请重新检测。"
        case .fanless: return "未检测到风扇。"
        case .available: break
        }
        if center.thermal != .nominal || center.issue == .thermal { return "温度偏高，已暂停手动调速。" }
        if center.issue == .menu || center.issue == .occupied || center.probe.fans.contains(where: { $0.source == .manual }) {
            return "请在其他调速工具中恢复自动控制，再退出该工具。"
        }
        if center.limits == nil { return "风扇读数不完整，或多台风扇没有共同可用的转速。" }
        return center.serviceMessage ?? center.issue?.rawValue ?? "正在检测"
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("风扇调速").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(center.recoveryUnconfirmed ? "等待恢复" : "检测状态")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 27)
                    .background(Color.sunny, in: Capsule())
            }
            Spacer()
            VStack(spacing: 0) {
                check("fan", "参考范围", hardwareStatus)
                Color.separatorLine.frame(height: 1)
                check("link", "MacFanPro 服务", serviceStatus)
                Color.separatorLine.frame(height: 1)
                check("thermometer.medium", "温度核验", temperatureStatus)
            }
            .padding(.horizontal, 16)
            .background(Color.canvasBase.opacity(0.78), in: .rect(cornerRadius: 16))
            Spacer()
            Text(guidance)
                .font(.system(size: 13.5)).lineSpacing(4)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let date = center.confirmedAt {
                HStack {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text("上次检测 \(date, format: .dateTime.hour().minute().second())").monospacedDigit()
                }
                .font(.system(size: 12)).foregroundStyle(Color.subtle).padding(.bottom, 14)
            }
            HStack(spacing: 12) {
                Button { center.refresh() } label: {
                    Text("重新检测").frame(maxWidth: .infinity).frame(height: 42)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 12))
                }
                if !center.probe.fans.isEmpty {
                    Button { guide.toggle() } label: {
                        HStack(spacing: 7) {
                            Text("风扇服务")
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity).frame(height: 42).foregroundStyle(Color.cardBase)
                        .background(Color.onSurface, in: .rect(cornerRadius: 12))
                    }
                    .popover(isPresented: $guide) { setupHelp }
                }
            }
            .font(.system(size: 14, weight: .semibold))
        }
    }

    private func check(_ symbol: String, _ name: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 19).accessibilityHidden(true)
            Text(name).foregroundStyle(Color.subtle)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit().fixedSize()
        }
        .frame(height: 52)
    }

    private var controls: some View {
        let range = center.limits ?? center.target...center.target
        let blocked = center.isActive || center.restoring || center.managingService
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("风扇调速").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    guide.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "info.circle")
                        Text("风扇服务")
                    }
                    .foregroundStyle(Color.subtle).frame(height: 28)
                }
                .popover(isPresented: $guide) { setupHelp }
            }
            Spacer()
            HStack(alignment: .center) {
                Text("目标转速").fontWeight(.medium)
                if center.probe.fans.count > 1 {
                    Text("全部风扇").font(.system(size: 12)).foregroundStyle(Color.subtle)
                }
                Spacer()
                adjustButton("minus", lower: true, allowed: !blocked && center.target > range.lowerBound)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(center.target > 0 && center.limits != nil ? String(center.target) : "—")
                        .font(.value(23))
                    Text("RPM").font(.system(size: 10)).foregroundStyle(Color.subtle)
                }
                .fixedSize().frame(minWidth: 108)
                adjustButton("plus", lower: false, allowed: !blocked && center.target < range.upperBound)
            }
            FanSpeedTrack(target: $center.target, range: range)
                .disabled(range.lowerBound == range.upperBound || blocked)
                .padding(.top, 13)
            HStack {
                Text(center.limits.map { String($0.lowerBound) } ?? "—")
                Spacer()
                Text(center.limits.map { String($0.upperBound) } ?? "—")
            }
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.subtle).padding(.top, 3)
            Spacer()
            Text("锁定时长").fontWeight(.medium)
            HStack(spacing: 10) {
                ForEach(FanDuration.allCases, id: \.rawValue) { length in
                    let selected = center.duration == length
                    Button {
                        center.duration = length
                    } label: {
                        Text(length == .continuous ? "持续" : "\(length.rawValue) 分钟").fontWeight(selected ? .semibold : .medium)
                            .fixedSize().frame(maxWidth: .infinity).frame(height: 38)
                            .background(selected ? Color.sunny : Color.canvasBase, in: .rect(cornerRadius: 11))
                    }
                    .disabled(blocked).opacity(blocked ? 0.62 : 1)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.top, 14)
            Spacer()
            Color.separatorLine.frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: center.isActive ? "fan" : "info.circle")
                Text(status).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let expiry = center.expires {
                    Text("截至 \(expiry.formatted(date: .omitted, time: .shortened))")
                        .monospacedDigit().fixedSize()
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(Color.subtle).frame(minHeight: 66)
            actionBar
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if center.managingService {
                ProgressView().controlSize(.small)
                Text("等待系统确认")
            } else if center.isActive || center.restoring {
                Button { center.restore() } label: {
                    primary(center.restoring ? "正在恢复自动" : "恢复自动", symbol: "arrow.counterclockwise")
                }
                .disabled(center.restoring)
            } else if center.issue == .missing {
                Button { manage(.install) } label: {
                    primary("安装服务", symbol: "arrow.down.circle")
                }
            } else if center.issue == .offline && managed {
                Button { manage(.start) } label: {
                    primary("启动服务", symbol: "play.fill")
                }
            } else {
                Button {
                    pending = Request(rpm: center.target, minutes: center.duration)
                } label: {
                    primary("锁定转速", symbol: "lock.fill")
                }
                .disabled(!center.ready).opacity(center.ready ? 1 : 0.5)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .frame(maxWidth: .infinity).frame(height: 42)
    }

    private func primary(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(title)
        }
        .frame(maxWidth: .infinity).frame(height: 42).foregroundStyle(Color.cardBase)
        .background(Color.onSurface, in: .rect(cornerRadius: 12))
    }

    private func adjustButton(_ symbol: String, lower: Bool, allowed: Bool) -> some View {
        Button {
            center.target += lower ? -1 : 1
        } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .frame(width: 29, height: 29).background(Color.canvasBase, in: Circle())
        }
        .disabled(!allowed).opacity(allowed ? 1 : 0.5)
        .accessibilityLabel(lower ? "降低 1 RPM" : "提高 1 RPM")
    }

    private var status: String {
        if center.restoring || center.isActive { return center.note ?? "正在检查读数" }
        if center.managingService { return "正在配置 MacFanPro 后台服务，不会锁定转速。" }
        if let message = center.serviceMessage { return message }
        if center.issue == .missing {
            return "首次调速需安装 MacFanPro 后台服务。\n管理员授权后，服务会随系统启动，风扇仍由系统控制。"
        }
        if let issue = center.issue { return issue.rawValue }
        if let note = center.note { return note }
        if center.thermal != .nominal { return "待热状态恢复正常后再锁定。" }
        return center.duration == .continuous
            ? "没有时间上限。\n退出 Undula、休眠或温度异常时会请求恢复自动。"
            : "到时自动停止。\n退出 Undula、休眠或温度异常时会提前结束。"
    }

    private var setupHelp: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("风扇服务").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(serviceStatus).font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Color.canvasBase, in: Capsule())
            }
            Text("Undula 内置 MacFanPro \(FanBridge.version) 后台组件，\n不需要另装菜单栏应用。\n安装和移除由 macOS 请求管理员授权。")
                .lineSpacing(3)
            Color.separatorLine.frame(height: 1)
            Text("持续锁定没有倒计时。点「恢复自动」可随时停止。\n退出、休眠、过热或监护中断时会请求交还系统控制。")
                .foregroundStyle(Color.subtle).lineSpacing(3)
            if managed && !center.isActive && !center.restoring && !center.recoveryUnconfirmed
                && center.probe.automatic && !center.managingService {
                Button {
                    guide = false
                    confirmRemoval = true
                } label: {
                    Text("移除服务").fontWeight(.semibold)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background(Color.canvasBase, in: .rect(cornerRadius: 11))
                }
                .buttonStyle(SoftPress())
            }
        }
        .font(.system(size: 13.5)).lineLimit(nil)
        .frame(width: 334, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(21).foregroundStyle(Color.onSurface).background(Color.cardBase)
        .environment(\.colorScheme, .light)
    }

}

private struct FanSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.cardBase)
            .shadow(color: .black.opacity(0.035), radius: 7, y: 3)
    }
}

private struct FanSpeedTrack: View {
    @Binding var target: Int
    let range: ClosedRange<Int>
    @Environment(\.isEnabled) private var enabled
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { g in
            let width = max(1, g.size.width - 22)
            let distance = range.upperBound - range.lowerBound
            let fraction = min(1, max(0, CGFloat(target - range.lowerBound) / CGFloat(max(1, distance))))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.canvasBase).frame(height: 7)
                Capsule().fill(Color.sunny).frame(width: width * fraction + 11, height: 7)
                Circle().fill(Color.onSurface).frame(width: 22, height: 22)
                    .overlay(Circle().fill(Color.cardBase).frame(width: 6, height: 6))
                    .scaleEffect(dragging && !reduce ? 1.10 : 1)
                    .animation(reduce ? nil : .easeOut(duration: 0.12), value: dragging)
                    .offset(x: width * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in
                        active = true
                    }
                    .onChanged { event in
                        guard enabled else { return }
                        let t = min(1, max(0, (event.location.x - 11) / width))
                        target = range.lowerBound + Int((t * CGFloat(distance)).rounded())
                    })
        }
        .frame(height: 28).opacity(enabled ? 1 : 0.48)
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { Double(target) }, set: { target = Int($0.rounded()) }),
                in: Double(range.lowerBound)...Double(max(range.lowerBound + 1, range.upperBound)), step: 1
            )
            .accessibilityLabel("目标转速")
        }
    }
}

private struct Rotor: View {
    let rpm: Int
    let visible: Bool
    @State private var rotating = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let moving = visible && rpm > 0 && !reduce
        ZStack {
            Circle().fill(Color.canvasBase)
            Canvas { ctx, size in
                let radius = size.width / 2
                ctx.translateBy(x: radius, y: radius)
                ctx.scaleBy(x: radius / 90, y: radius / 90)
                var blade = Path()
                blade.move(to: CGPoint(x: -8, y: -13))
                blade.addCurve(
                    to: CGPoint(x: -21, y: -57), control1: .init(x: -12, y: -29), control2: .init(x: -24, y: -32))
                blade.addCurve(
                    to: CGPoint(x: 14, y: -76), control1: .init(x: -18, y: -76), control2: .init(x: -2, y: -79))
                blade.addCurve(
                    to: CGPoint(x: 31, y: -52), control1: .init(x: 30, y: -73), control2: .init(x: 37, y: -65))
                blade.addCurve(
                    to: CGPoint(x: 6, y: -12), control1: .init(x: 25, y: -39), control2: .init(x: 10, y: -33))
                blade.closeSubpath()
                for _ in 0..<6 {
                    ctx.fill(
                        blade,
                        with: .linearGradient(
                            Gradient(colors: [
                                Color.onSurface.opacity(0.76), Color.onSurface,
                            ]), startPoint: .init(x: -10, y: -73), endPoint: .init(x: 18, y: -20)))
                    ctx.rotate(by: .degrees(60))
                }
            }
            .drawingGroup().rotationEffect(.degrees(rotating ? 360 : 0))
            .animation(
                moving
                    ? .linear(duration: max(2.4, 6 - Double(rpm) / 1900)).repeatForever(autoreverses: false) : nil,
                value: rotating
            )
            .onChange(of: moving, initial: true) { rotating = moving }
            Circle().fill(Color.canvasBase).frame(width: 45, height: 45)
            Circle().fill(Color.sunny).frame(width: 33, height: 33)
        }
    }
}
