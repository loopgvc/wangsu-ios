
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
        /// 显示模式：上传+下载/只看上传/只看下载
        var displayMode: SpeedDisplayMode = .both
        /// 横屏隐藏：true 时岛上不显示数字
        var hidden: Bool = false
        /// 上传/下载数字颜色（十六进制，跟设置同步）
        var upColorHex: String = SpeedColor.defaultUpHex
        var downColorHex: String = SpeedColor.defaultDownHex
    }
    var title: String
}
#endif
