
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
    // 小于 1K/s 直接隐藏不显示 --；只剩一侧时居中，两侧都隐藏只剩空白
    private var down: String { FormatSpeed.compact(entry.snap.downBytesPerSec) }
    private var up: String { FormatSpeed.compact(entry.snap.upBytesPerSec) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.snap.networkName).font(.caption).foregroundStyle(.secondary)
            if !down.isEmpty && !up.isEmpty {
                // 整组居中
                HStack(spacing: 12) {
                    Text(up).font(.headline).foregroundStyle(.orange).monospacedDigit()
                    Text(down).font(.headline).foregroundStyle(.cyan).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .center)
            } else if !down.isEmpty {
                Text(down).font(.headline).foregroundStyle(.cyan).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if !up.isEmpty {
                Text(up).font(.headline).foregroundStyle(.orange).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            Text("今日 上传 \(FormatSpeed.bytes(entry.snap.todayUp)) 下载 \(FormatSpeed.bytes(entry.snap.todayDown))")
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
/// 紧凑格式无箭头：小于 1K 返回空串隐藏 / 850K/s / 1M/s / 1.2M/s
private func islandSpeed(_ bps: Double) -> String {
    FormatSpeed.compact(bps)
}
/// 紧凑态一侧：一行数字如 850K/s、1M/s，无箭头；平平更新不翻转
private struct CompactSpeedView: View {
    var bps: Double
    var color: Color
    var fontScale: Double
    var opacity: Double
    /// 只剩一侧时把数字拆成两半分居摄像头左右，视觉上居中；
    /// text 非空时显示 text 而不是整串
    var text: String? = nil
    var body: some View {
        Text(text ?? islandSpeed(bps))
            .font(.system(size: 13 * fontScale, weight: .semibold))
            .foregroundStyle(color.opacity(opacity))
            .monospacedDigit()
            .contentTransition(.identity)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(minWidth: text == nil ? 54 : 0)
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
                    if !((!context.state.hidden && context.state.displayMode.showUp) ? islandSpeed(context.state.upBytesPerSec) : "").isEmpty && !((!context.state.hidden && context.state.displayMode.showDown) ? islandSpeed(context.state.downBytesPerSec) : "").isEmpty {
                        // 整组居中
                        HStack(spacing: 16) {
                            Text(((!context.state.hidden && context.state.displayMode.showUp) ? islandSpeed(context.state.upBytesPerSec) : ""))
                                .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                                .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit()
                            Text(((!context.state.hidden && context.state.displayMode.showDown) ? islandSpeed(context.state.downBytesPerSec) : ""))
                                .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                                .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .center)
                    } else if !((!context.state.hidden && context.state.displayMode.showUp) ? islandSpeed(context.state.upBytesPerSec) : "").isEmpty {
                        // 只剩一侧：居中
                        Text(((!context.state.hidden && context.state.displayMode.showUp) ? islandSpeed(context.state.upBytesPerSec) : ""))
                            .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                            .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else if !((!context.state.hidden && context.state.displayMode.showDown) ? islandSpeed(context.state.downBytesPerSec) : "").isEmpty {
                        Text(((!context.state.hidden && context.state.displayMode.showDown) ? islandSpeed(context.state.downBytesPerSec) : ""))
                            .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                            .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .center)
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
            // 小于 1K/s 的一侧直接隐藏；只剩一侧时居中显示：
            // 展开态放中间区，紧凑态把数字拆两半分居摄像头左右，
            // 两侧都有时保持左上传右下载。
            let upText = (!context.state.hidden && context.state.displayMode.showUp) ? islandSpeed(context.state.upBytesPerSec) : ""
            let downText = (!context.state.hidden && context.state.displayMode.showDown) ? islandSpeed(context.state.downBytesPerSec) : ""
            let singleText = (!upText.isEmpty && downText.isEmpty) ? upText
                : ((upText.isEmpty && !downText.isEmpty) ? downText : "")
            let singleColor = !upText.isEmpty && downText.isEmpty
                ? Color(speedHex: context.state.upColorHex)
                : Color(speedHex: context.state.downColorHex)
            let splitAt = singleText.index(singleText.startIndex,
                                           offsetBy: (singleText.count + 1) / 2)
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // 整组居中：两侧等宽分居摄像头左右；只剩一侧拆两半居中
                    if !singleText.isEmpty {
                        Text(String(singleText[..<splitAt]))
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(singleColor.opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .trailing)
                    } else {
                        Text(upText)
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .trailing)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !singleText.isEmpty {
                        Text(String(singleText[splitAt...]))
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(singleColor.opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .leading)
                    } else {
                        Text(downText)
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .leading)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("\(context.state.networkName) · \(String(format: "%.0f", context.state.fps)) FPS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                if !singleText.isEmpty {
                    CompactSpeedView(bps: 0, color: singleColor,
                                     fontScale: context.state.fontScale, opacity: context.state.opacity,
                                     text: String(singleText[..<splitAt]))
                } else if !upText.isEmpty {
                    CompactSpeedView(bps: context.state.upBytesPerSec,
                                     color: Color(speedHex: context.state.upColorHex),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity)
                }
            } compactTrailing: {
                if !singleText.isEmpty {
                    CompactSpeedView(bps: 0, color: singleColor,
                                     fontScale: context.state.fontScale, opacity: context.state.opacity,
                                     text: String(singleText[splitAt...]))
                } else if !downText.isEmpty {
                    CompactSpeedView(bps: context.state.downBytesPerSec,
                                     color: Color(speedHex: context.state.downColorHex),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity)
                }
            } minimal: {
                Image(systemName: "speedometer").foregroundStyle(Color(speedHex: context.state.downColorHex))
            }
        }
    }
}
#endif
