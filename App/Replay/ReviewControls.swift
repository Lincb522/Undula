import SwiftUI

struct ReviewFooter: View {
    let model: Monitor
    var body: some View {
        HStack(spacing: 14) {
            Button {
                model.dismissInspection()
            } label: {
                Label(
                    "返回"
                        + (model.quickPair != nil
                            ? "回看" : model.clip != nil && model.comparing ? "记录对比" : model.feature.title),
                    systemImage: "arrow.backward"
                )
                .fontWeight(.semibold).padding(.horizontal, 12).frame(height: 32)
                .background(Color.white, in: .rect(cornerRadius: 10))
            }
            .keyboardShortcut(.cancelAction)
            if let pair = model.quickPair, let entry = pair.first {
                Text("游标两侧各取 \(entry.samples) 个连续样本，最多回溯和前进 60 秒。").foregroundStyle(Color.subtle)
                Spacer()
                Text("临时对比 · 未保存").foregroundStyle(Color.subtle)
            } else if let clip = model.clip {
                Text(note(clip)).foregroundStyle(Color.subtle)
                Spacer()
                if clip.recent {
                    Button {
                        model.reviewRecent()
                    } label: {
                        Label("更新至现在", systemImage: "arrow.clockwise")
                    }
                    .help("重新读取最近 15 分钟，重置当前选区")
                }
                if !model.comparing {
                    Button {
                        model.compareRecords()
                    } label: {
                        Label("记录对比", systemImage: "rectangle.split.2x1")
                    }
                }
            } else {
                Text("仅比较已保存的摘要，缺少的指标显示为横线。").foregroundStyle(Color.subtle)
                Spacer()
                Button {
                    model.reviewRecent()
                } label: {
                    Label("负载回看", systemImage: "gobackward")
                }
                .disabled(!model.canReview(from: Date().addingTimeInterval(-900), to: Date()))
                Button {
                    model.showRecord = true
                } label: {
                    Label("性能记录", systemImage: "record.circle")
                }
            }
        }
        .buttonStyle(SoftPress()).padding(.horizontal, 5).lineLimit(1)
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.onSurface)
    }
    private func note(_ clip: ReviewClip) -> String {
        if clip.gaps > 0 { return "有 \(clip.gaps) 处采样中断，回放和累计已跳过空缺。" }
        if !clip.recent { return clip.partial ? "仅覆盖部分时段 · 显示同时段整机负载" : "显示同时段整机负载，包含其他应用的活动。" }
        return "拖动曲线或按 ← → 查看同一时刻的读数。"
    }
}
