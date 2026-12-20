
import Foundation
#if canImport(ActivityKit)
import ActivityKit
struct SpeedActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var downBytesPerSec: Double
        var upBytesPerSec: Double
        var networkName: String
        var fps: Double
        var updatedAt: Date
        /// 数字大小倍率 / 透明度，跟设置页滑杆同步（真装版灵动岛也生效）
        var fontScale: Double = 1.0
        var opacity: Double = 1.0
    }
    var title: String
}
#endif
