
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
            Text(FormatSpeed.speed(entry.snap.downBytesPerSec, mbps: false))
                .font(.headline).foregroundStyle(.cyan).monospacedDigit()
            Text(FormatSpeed.speed(entry.snap.upBytesPerSec, mbps: false))
                .font(.headline).foregroundStyle(.orange).monospacedDigit()
            Text("今日 下载 \(FormatSpeed.bytes(entry.snap.todayDown)) 上传 \(FormatSpeed.bytes(entry.snap.todayUp))")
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
/// 小于 1KB/s 显示 --，不显示具体小数字
private func islandSpeed(_ bps: Double) -> String {
    bps < 1024 ? "--" : FormatSpeed.speed(bps, mbps: false)
}
/// 紧凑态拆成两行：上行只放数字，下行放箭头+单位（如 6.0 / ↑ K/s）
private func islandSpeedParts(_ bps: Double) -> (value: String, unit: String) {
    if bps < 1024 { return ("--", "K/s") }
    let kb = bps / 1024
    if kb < 99.95 { return (String(format: "%.1f", kb), "K/s") }
    if kb < 1023.5 { return (String(format: "%.0f", kb), "K/s") }
    let mb = kb / 1024
    if mb < 9.95 { return (String(format: "%.1f", mb), "M/s") }
    if mb < 1023.5 { return (String(format: "%.0f", mb), "M/s") }
    return (String(format: "%.1f", mb / 1024), "G/s")
}
/// 紧凑态一侧：白字数字在上，小灰单位在下，箭头蓝/绿；平平更新，不做翻转动画
private struct CompactSpeedView: View {
    var bps: Double
    var arrow: String
    var arrowColor: Color
    var fontScale: Double
    var opacity: Double
    var body: some View {
        let parts = islandSpeedParts(bps)
        VStack(alignment: .center, spacing: 0) {
            Text(parts.value)
                .font(.system(size: 13 * fontScale, weight: .semibold))
                .foregroundStyle(Color.white.opacity(opacity))
                .monospacedDigit()
                .contentTransition(.identity)
            HStack(spacing: 1) {
                Text(arrow).foregroundStyle(arrowColor.opacity(opacity))
                Text(parts.unit).foregroundStyle(Color.gray.opacity(opacity))
            }
            .font(.system(size: 9 * fontScale, weight: .semibold))
            .contentTransition(.identity)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(minWidth: 34)
        .transaction { $0.animation = nil }
        .animation(nil, value: bps)
    }
}
struct SpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            // 锁屏：左上传右下载，大小/透明度跟设置走
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text(context.state.networkName).font(.caption).foregroundStyle(.secondary)
                    if !context.state.hidden && context.state.displayMode.showUp {
                        Text(islandSpeed(context.state.upBytesPerSec))
                            .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                            .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit()
                    }
                    if !context.state.hidden && context.state.displayMode.showDown {
                        Text(islandSpeed(context.state.downBytesPerSec))
                            .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                            .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit()
                    }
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
            .transaction { $0.animation = nil }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(!context.state.hidden && context.state.displayMode.showUp ? islandSpeed(context.state.upBytesPerSec) : "")
                        .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                        .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(!context.state.hidden && context.state.displayMode.showDown ? islandSpeed(context.state.downBytesPerSec) : "")
                        .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                        .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("\(context.state.networkName) · \(String(format: "%.0f", context.state.fps)) FPS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                // 紧凑态左边上传：数字上、↑K/s下（横屏隐藏/只看下载时不显示）
                if !context.state.hidden && context.state.displayMode.showUp {
                    CompactSpeedView(bps: context.state.upBytesPerSec, arrow: "↑",
                                     arrowColor: Color(red: 0.04, green: 0.52, blue: 1.0),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity)
                }
            } compactTrailing: {
                // 紧凑态右边下载：数字上、↓K/s下（横屏隐藏/只看上传时不显示）
                if !context.state.hidden && context.state.displayMode.showDown {
                    CompactSpeedView(bps: context.state.downBytesPerSec, arrow: "↓",
                                     arrowColor: Color(red: 0.19, green: 0.82, blue: 0.35),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity)
                }
            } minimal: {
                Image(systemName: "speedometer").foregroundStyle(Color(speedHex: context.state.downColorHex))
            }
        }
    }
}
#endif
