import ActivityKit
import SwiftUI
import WidgetKit

private struct TimeLeft: View {
    let info: RecordingAttributes
    var body: some View {
        Text(timerInterval: info.start...info.deadline, countsDown: true, showsHours: false)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).frame(width: 55)
    }
}

private struct RecordingSummary: View {
    let context: ActivityViewContext<RecordingAttributes>
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "waveform.path.ecg").font(.title2)
            VStack(alignment: .leading, spacing: 5) {
                Text(context.state.complete ? "记录已结束" : "性能记录").font(.headline)
                Text("内存压力  \(context.state.pressure)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                if !context.state.complete { TimeLeft(info: context.attributes) }
                Text("CPU 峰值  \(context.state.peakCPU.map { "\($0)%" } ?? "—")").font(.caption)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .padding()
    }
}

@main
struct RecordingWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            RecordingSummary(context: context)
                .widgetURL(URL(string: "qifu-monitor://session"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("性能记录", systemImage: "waveform.path.ecg")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimeLeft(info: context.attributes)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("CPU 峰值  \(context.state.peakCPU.map { "\($0)%" } ?? "—")")
                        Spacer()
                        Text("内存压力  \(context.state.pressure)")
                    }
                    .font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                }
            } compactLeading: {
                Image(systemName: "waveform.path.ecg")
            } compactTrailing: {
                TimeLeft(info: context.attributes)
            } minimal: {
                Image(systemName: "waveform.path.ecg")
            }
            .widgetURL(URL(string: "qifu-monitor://session"))
        }
    }
}
