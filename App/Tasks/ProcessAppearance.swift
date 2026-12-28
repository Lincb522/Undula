import AppKit
import SwiftUI

/// These labels are presentation hints only. They do not grant permission to act on a process.
enum ProcessCategory: CaseIterable {
    case application, development, system, other

    // The task manager does not inspect command lines. Keep the name hints specific, and avoid
    // ambiguous short names like "ld". Verified developer metadata takes precedence if available.
    private static let developmentNames: Set<String> = [
        "xcode", "xcodebuild", "xcbuild", "xcbuildservice", "xcbbuildservice", "swbbuildservice",
        "swiftbuildservice", "swift-build-service", "sourcekitservice", "sourcekit-lsp", "sourcekitd",
        "swift-plugin-server", "swift-driver", "swift-frontend", "swiftc", "swift-build", "swift-test",
        "swift-package", "swift-autolink-extract", "swift-emit-module", "xctest", "xctestmanagerd",
        "xctestbootstrap", "clang", "clang++", "actool", "ibtool", "metallib", "lldb-rpc-server",
        "coresimulatorservice", "com.apple.coresimulator.coresimulatorservice",
    ]

    static func classify(name: String, pid: pid_t, uid: uid_t, application: Bool, developer: Bool) -> Self {
        if application { return .application }
        if developer { return .development }
        if pid <= 1 || uid == 0 { return .system }
        return developmentNames.contains(name.lowercased()) ? .development : .other
    }

    var title: String {
        switch self {
        case .application: "应用"
        case .development: "开发工具"
        case .system: "系统"
        case .other: "其他进程"
        }
    }

    var explanation: String {
        switch self {
        case .application: "普通应用显示原图标，缺少图标时显示蓝色方格。"
        case .development: "紫色括号表示已识别的开发工具或名称匹配的编译、调试服务。"
        case .system: "灰蓝齿轮表示内核、启动服务和其他以 root 身份运行的进程。"
        case .other: "绿色叠层表示其余进程，包括应用的后台辅助进程。"
        }
    }

    var symbol: String {
        switch self {
        case .application: "square.grid.2x2.fill"
        case .development: "chevron.left.forwardslash.chevron.right"
        case .system: "gearshape.fill"
        case .other: "square.3.layers.3d"
        }
    }

    var ink: Color {
        switch self {
        case .application: Color(red: 0.13, green: 0.37, blue: 0.73)
        case .development: Color(red: 0.42, green: 0.24, blue: 0.68)
        case .system: Color(red: 0.30, green: 0.37, blue: 0.46)
        case .other: Color(red: 0.02, green: 0.40, blue: 0.32)
        }
    }
}

extension RunningTask {
    var category: ProcessCategory {
        ProcessCategory.classify(
            name: name, pid: id.pid, uid: uid, application: app != nil, developer: tool != nil)
    }
}

private struct CategoryMark: View {
    let category: ProcessCategory
    let size: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        Image(systemName: category.symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(category.ink)
            .frame(width: size, height: size)
            .background(category.ink.opacity(0.12), in: shape)
            .overlay {
                if contrast == .increased { shape.strokeBorder(category.ink, lineWidth: 1) }
            }
            .accessibilityHidden(true)
    }
}

/// One entry per mounted application icon. The slot is discarded with its row. Cache a missing
/// image as well so a change in CPU or memory never triggers another request for the same icon.
struct ProcessIconSlot {
    private(set) var id: RunningID?
    private(set) var image: NSImage?

    mutating func resolve(_ id: RunningID, appPID: pid_t, terminated: Bool, load: () -> NSImage?) {
        guard appPID == id.pid, !terminated else {
            self = ProcessIconSlot()
            return
        }
        guard self.id != id else { return }
        self.id = id
        image = load()
    }
}

private struct ApplicationMark: View {
    let id: RunningID
    let application: NSRunningApplication
    let size: CGFloat
    @State private var slot = ProcessIconSlot()

    var body: some View {
        Group {
            if slot.id == id, let icon = slot.image {
                Image(nsImage: icon).renderingMode(.original)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: size, height: size)
            } else {
                CategoryMark(category: .application, size: size)
            }
        }
        .onAppear {
            slot.resolve(id, appPID: application.processIdentifier, terminated: application.isTerminated) {
                application.icon
            }
        }
    }
}

struct ProcessMark: View {
    let task: RunningTask
    let size: CGFloat

    var body: some View {
        Group {
            if let app = task.app {
                ApplicationMark(id: task.id, application: app, size: size).id(task.id)
            } else {
                CategoryMark(category: task.category, size: size)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

struct ProcessLegend: View {
    var body: some View {
        HStack(spacing: 11) {
            Text("图例").foregroundStyle(Color.subtle)
            ForEach(ProcessCategory.allCases, id: \.self) { category in
                HStack(spacing: 4) {
                    CategoryMark(category: category, size: 17)
                    Text(category.title).fontWeight(.medium).foregroundStyle(Color.onSurface)
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint(category.explanation)
                .help(category.explanation)
            }
        }
        .fixedSize()
    }
}
