import AppKit
import Observation

// Stable string identifiers belong to the user's settings. The integer passed
// to Carbon is only used inside this launch of Undula.
enum QuickAction: String, CaseIterable, Identifiable {
    case palette, tasks, overview, power, xcode, fans, hardware, usage
    case memory, disk, mole
    case ports, run, away, writes, automation
    case day, snapshots, charges, record, compare, insights
    case dashboard, status, notch, floating, background, settings, shortcuts

    var id: String { rawValue }
    var registrationID: Int { Self.allCases.firstIndex(of: self)! + 1 }
    var title: String { info.title }
    var symbol: String { info.symbol }
    var group: String { info.group }
    var keywords: String { rawValue + " " + info.aliases }

    private var info: (title: String, symbol: String, group: String, aliases: String) {
        switch self {
        case .palette: ("快捷操作", "command", "全局", "kuaijie kjcz quick actions 搜索 命令面板")
        case .tasks: (Feature.tasks.title, Feature.tasks.symbol, "监测", "renwuguanli rwgl 进程 pid process activity monitor task manager")
        case .overview: (Feature.overview.title, Feature.overview.symbol, "监测", "gailan gl cpu ram 内存 网络 电池")
        case .power: (Feature.power.title, Feature.power.symbol, "监测", "haodian hd 电池 电量 battery")
        case .xcode: (Feature.xcode.title, Feature.xcode.symbol, "监测", "编译 构建 测试 build bianyi goujian")
        case .fans: (Feature.fans.title, Feature.fans.symbol, "监测", "fengshan fs 转速 散热 锁定 rpm")
        case .hardware: (Feature.hardware.title, Feature.hardware.symbol, "监测", "yingjian yj gpu 温度 硬盘")
        case .usage: ("键鼠统计", Feature.usage.symbol, "监测", "jianshu js 键盘 鼠标 点击 keyboard mouse")
        case .memory: (CleanupMode.memory.rawValue, "memorychip", "清理", "neicun ncql 内存回收 ram clean qingli")
        case .disk: (CleanupMode.disk.rawValue, "internaldrive", "清理", "cipan cpql 缓存 磁盘扫描 clean qingli")
        case .mole: (CleanupMode.mole.rawValue, "magnifyingglass", "清理", "深度扫描 shensao clean qingli")
        case .ports: (ToolTab.ports.title, ToolTab.ports.symbol, "工具", "duankou ditu dkdt localhost tcp udp 监听")
        case .run: (ToolTab.run.title, ToolTab.run.symbol, "工具", "等待 dengta paowan watch finish")
        case .away: (ToolTab.away.title, ToolTab.away.symbol, "工具", "lixi lxjl 离开")
        case .writes: (ToolTab.writes.title, ToolTab.writes.symbol, "工具", "xieru xrzz 磁盘 进程")
        case .automation: (ToolTab.automation.title, ToolTab.automation.symbol, "工具", "zidonghua zdh 规则 触发 rules")
        case .day: ("24 小时时间轴", "clock", "历史", "shijianzhou sjz 回看 时间线 timeline")
        case .snapshots: ("进程快照", "square.on.square", "历史", "jincheng kuaizhao jckz pid process")
        case .charges: ("充电记录", "battery.100percent.bolt", "历史", "chongdian cdjl 电池 battery charging")
        case .record: ("性能记录", "record.circle", "历史", "xingneng jilu xn jl 录制 session")
        case .compare: ("记录对比", "rectangle.split.2x1", "历史", "jilu duibi 比较")
        case .insights: ("引擎与洞察", "waveform.path.ecg", "历史", "yinqing dongcha engine")
        case .dashboard: ("显示主窗口", "macwindow", "窗口", "zhuchuangkou 主界面 show undula")
        case .status: ("切换状态小窗", "menubar.rectangle", "窗口", "zhuangtai xiaochuang 菜单栏 tray")
        case .notch: ("切换刘海面板", "macbook", "窗口", "liuhai lh")
        case .floating: ("切换悬浮窗", "rectangle.on.rectangle", "窗口", "xuanfu xfc 浮窗 float")
        case .background: ("后台运行", "arrow.down.right.and.arrow.up.left", "窗口", "houtai 隐藏 主窗口 hide")
        case .settings: ("设置", "slider.horizontal.3", "偏好", "shezhi sz preferences")
        case .shortcuts: ("快捷键设置", "keyboard", "偏好", "kuaijiejian kjj shezhi 热键 改键 hotkey")
        }
    }
}

extension Monitor {
    /// Navigating to a cleanup or recording page never starts that operation.
    func showDestination(_ action: QuickAction) {
        showRecord = false
        signatureID = nil
        switch action {
        case .tasks: select(.tasks)
        case .overview: select(.overview)
        case .power: select(.power)
        case .xcode: select(.xcode)
        case .fans: select(.fans)
        case .hardware: hardwareMore = false; select(.hardware)
        case .usage: select(.usage)
        case .memory: openMemoryCleanup()
        case .disk: cleanupMode = .disk; select(.cleanup)
        case .mole: cleanupMode = .mole; select(.cleanup)
        case .ports: openTool(.ports)
        case .run: openTool(.run)
        case .away: openTool(.away)
        case .writes: openTool(.writes)
        case .automation: openTool(.automation)
        case .day: openInsights(.day)
        case .snapshots: openSnapshots()
        case .charges: openCharges()
        case .record: showRecord = true
        case .compare: compareRecords()
        case .insights: openInsights()
        case .settings: settings()
        case .shortcuts: settings(.shortcuts)
        case .dashboard, .palette, .status, .notch, .floating, .background: break
        }
    }
}
