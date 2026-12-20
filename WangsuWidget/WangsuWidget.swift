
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
private func laUpText(_ state: SpeedActivityAttributes.ContentState) -> String {
    (!state.hidden && state.displayMode.showUp) ? islandSpeed(state.upBytesPerSec) : ""
}
private func laDownText(_ state: SpeedActivityAttributes.ContentState) -> String {
    (!state.hidden && state.displayMode.showDown) ? islandSpeed(state.downBytesPerSec) : ""
}
private func laSingleText(_ state: SpeedActivityAttributes.ContentState) -> String {
    let u = laUpText(state)
    let d = laDownText(state)
    if !u.isEmpty && d.isEmpty { return u }
    if u.isEmpty && !d.isEmpty { return d }
    return ""
}
private func laSingleColor(_ state: SpeedActivityAttributes.ContentState) -> Color {
    if !laUpText(state).isEmpty && laDownText(state).isEmpty {
        return Color(speedHex: state.upColorHex)
    }
    return Color(speedHex: state.downColorHex)
}
private func laFirstHalf(_ text: String) -> String {
    String(text.prefix((text.count + 1) / 2))
}
private func laSecondHalf(_ text: String) -> String {
    String(text.dropFirst((text.count + 1) / 2))
}
struct SpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text(context.state.networkName).font(.caption).foregroundStyle(.secondary)
                    if !laUpText(context.state).isEmpty && !laDownText(context.state).isEmpty {
                        HStack(spacing: 16) {
                            Text(laUpText(context.state))
                                .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                                .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit()
                            Text(laDownText(context.state))
                                .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                                .foregroundStyle(Color(speedHex: context.state.downColorHex).opacity(context.state.opacity)).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .center)
                    } else if !laSingleText(context.state).isEmpty {
                        Text(laSingleText(context.state))
                            .font(.system(size: 20 * context.state.fontScale, weight: .bold))
                            .foregroundStyle(laSingleColor(context.state).opacity(context.state.opacity)).monospacedDigit()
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
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if !laSingleText(context.state).isEmpty {
                        Text(laFirstHalf(laSingleText(context.state)))
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(laSingleColor(context.state).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .trailing)
                    } else {
                        Text(laUpText(context.state))
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(Color(speedHex: context.state.upColorHex).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .trailing)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !laSingleText(context.state).isEmpty {
                        Text(laSecondHalf(laSingleText(context.state)))
                            .font(.system(size: 15 * context.state.fontScale, weight: .semibold))
                            .foregroundStyle(laSingleColor(context.state).opacity(context.state.opacity)).monospacedDigit().contentTransition(.identity)
                            .frame(minWidth: 60, alignment: .leading)
                    } else {
                        Text(laDownText(context.state))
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
                if !laSingleText(context.state).isEmpty {
                    CompactSpeedView(bps: 0, color: laSingleColor(context.state),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity,
                                     text: laFirstHalf(laSingleText(context.state)))
                } else if !laUpText(context.state).isEmpty {
                    CompactSpeedView(bps: context.state.upBytesPerSec,
                                     color: Color(speedHex: context.state.upColorHex),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity)
                }
            } compactTrailing: {
                if !laSingleText(context.state).isEmpty {
                    CompactSpeedView(bps: 0, color: laSingleColor(context.state),
                                     fontScale: context.state.fontScale, opacity: context.state.opacity,
                                     text: laSecondHalf(laSingleText(context.state)))
                } else if !laDownText(context.state).isEmpty {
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
