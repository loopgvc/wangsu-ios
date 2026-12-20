
import WidgetKit
import SwiftUI
#if canImport(ActivityKit)
import ActivityKit
#endif

struct SpeedEntry: TimelineEntry {
    var date: Date
    var snap: SharedSnapshot
}
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> SpeedEntry { SpeedEntry(date: Date(), snap: SharedSnapshot()) }
    func getSnapshot(in context: Context, completion: @escaping (SpeedEntry) -> Void) {
        completion(SpeedEntry(date: Date(), snap: SharedStore.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SpeedEntry>) -> Void) {
        let e = SpeedEntry(date: Date(), snap: SharedStore.load())
        completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(900))))
    }
}
struct WangsuWidgetView: View {
    var entry: SpeedEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.snap.networkName).font(.caption).foregroundStyle(.secondary)
            Text("↓ \(FormatSpeed.speed(entry.snap.downBytesPerSec, mbps: false))")
                .font(.headline).foregroundStyle(.cyan).monospacedDigit()
            Text("↑ \(FormatSpeed.speed(entry.snap.upBytesPerSec, mbps: false))")
                .font(.headline).foregroundStyle(.orange).monospacedDigit()
            Text("今日 ↓\(FormatSpeed.bytes(entry.snap.todayDown)) ↑\(FormatSpeed.bytes(entry.snap.todayUp))")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
struct WangsuWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WangsuWidget", provider: Provider()) { entry in
            WangsuWidgetView(entry: entry)
        }
        .configurationDisplayName("实时网速")
        .description("显示最近一次网速和今日流量")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

#if canImport(ActivityKit)
struct SpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            // 锁屏
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text(context.state.networkName).font(.caption).foregroundStyle(.secondary)
                    Text("↓ \(FormatSpeed.speed(context.state.downBytesPerSec, mbps: false))")
                        .font(.title3.bold()).foregroundStyle(.cyan).monospacedDigit()
                    Text("↑ \(FormatSpeed.speed(context.state.upBytesPerSec, mbps: false))")
                        .font(.title3.bold()).foregroundStyle(.orange).monospacedDigit()
                }
                Spacer()
                VStack {
                    Text(String(format: "%.0f", context.state.fps)).font(.title.bold()).monospacedDigit()
                    Text("FPS").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.6))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("↓\(FormatSpeed.speed(context.state.downBytesPerSec, mbps: false))")
                        .foregroundStyle(.cyan).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("↑\(FormatSpeed.speed(context.state.upBytesPerSec, mbps: false))")
                        .foregroundStyle(.orange).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("\(context.state.networkName) · \(String(format: "%.0f", context.state.fps)) FPS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                Text("↓\(FormatSpeed.speed(context.state.downBytesPerSec, mbps: false))")
                    .font(.caption).foregroundStyle(.cyan).monospacedDigit()
            } compactTrailing: {
                Text("↑\(FormatSpeed.speed(context.state.upBytesPerSec, mbps: false))")
                    .font(.caption).foregroundStyle(.orange).monospacedDigit()
            } minimal: {
                Image(systemName: "speedometer").foregroundStyle(.cyan)
            }
        }
    }
}
#endif
