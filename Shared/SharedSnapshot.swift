
import Foundation
import SwiftUI
struct SharedSnapshot: Codable {
    var downBytesPerSec: Double = 0
    var upBytesPerSec: Double = 0
    var networkName: String = "未知"
    var todayDown: Double = 0
    var todayUp: Double = 0
    var updatedAt: Date = Date()
}
enum SharedStore {
    static let groupID = "group.com.ksi.wangsu"
    static let key = "wangsu.snapshot"
    static func save(_ s: SharedSnapshot) {
        guard let d = UserDefaults(suiteName: groupID),
              let data = try? JSONEncoder().encode(s) else { return }
        d.set(data, forKey: key)
    }
    static func load() -> SharedSnapshot {
        guard let d = UserDefaults(suiteName: groupID),
              let data = d.data(forKey: key),
              let s = try? JSONDecoder().decode(SharedSnapshot.self, from: data) else { return SharedSnapshot() }
        return s
    }
}
/// 灵动岛显示模式：上传+下载 / 只看上传 / 只看下载（LC封面版和真装版共用）
enum SpeedDisplayMode: String, Codable, Hashable, CaseIterable {
    case both, upOnly, downOnly
    var showUp: Bool { self != .downOnly }
    var showDown: Bool { self != .upOnly }
}
/// 灵动岛数字颜色默认值与十六进制解析（LC封面版和真装版共用）
enum SpeedColor {
    static let defaultUpHex = "#FF9500"
    static let defaultDownHex = "#32ADE6"
    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else {
            return (0.2, 0.68, 0.9)
        }
        return (Double((v >> 16) & 0xff) / 255,
                Double((v >> 8) & 0xff) / 255,
                Double(v & 0xff) / 255)
    }
}
extension Color {
    init(speedHex hex: String) {
        let c = SpeedColor.rgb(hex)
        self.init(red: c.r, green: c.g, blue: c.b)
    }
}
enum FormatSpeed {
    /// 网速数字格式（主界面/LC封面版/真装版灵动岛/画中画/小组件共用这一处）：
    /// 几百 KB/s 不显示小数（如 850 KB/s）；大于 1 MB/s 只留一位小数（如 1.2 MB/s），
    /// 到两位数 MB 就只显示整数（如 15 MB/s），免得数字挤。
    static func speed(_ bytesPerSec: Double, mbps: Bool) -> String {
        if mbps {
            let v = bytesPerSec * 8 / 1_000_000
            return v >= 100 ? String(format: "%.0f Mbps", v) : String(format: "%.1f Mbps", v)
        }
        if bytesPerSec < 1024 { return String(format: "%.0f B/s", bytesPerSec) }
        let kb = bytesPerSec / 1024
        // 不到 100 KB 保留一位小数；几百 KB 直接整数，不显示小数点
        // （99.95 以上四舍五入会变成 100.0，提前按整数显示）
        if kb < 99.95 { return String(format: "%.1f KB/s", kb) }
        if kb < 1023.5 { return String(format: "%.0f KB/s", kb) }
        let mb = kb / 1024
        // 1 MB 以上只留一位小数，隐藏第二位；两位数 MB 只显示整数
        if mb < 9.95 { return String(format: "%.1f MB/s", mb) }
        return String(format: "%.0f MB/s", mb)
    }
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        if b < 1024*1024 { return String(format: "%.1f KB", b/1024) }
        if b < 1024*1024*1024 { return String(format: "%.1f MB", b/1024/1024) }
        return String(format: "%.2f GB", b/1024/1024/1024)
    }
}
