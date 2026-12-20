
import Foundation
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
enum FormatSpeed {
    static func speed(_ bytesPerSec: Double, mbps: Bool) -> String {
        if mbps {
            let v = bytesPerSec * 8 / 1_000_000
            return v >= 100 ? String(format: "%.0f Mbps", v) : String(format: "%.1f Mbps", v)
        }
        if bytesPerSec < 1024 { return String(format: "%.0f B/s", bytesPerSec) }
        if bytesPerSec < 1024*1024 { return String(format: "%.1f KB/s", bytesPerSec/1024) }
        return String(format: "%.2f MB/s", bytesPerSec/1024/1024)
    }
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        if b < 1024*1024 { return String(format: "%.1f KB", b/1024) }
        if b < 1024*1024*1024 { return String(format: "%.1f MB", b/1024/1024) }
        return String(format: "%.2f GB", b/1024/1024/1024)
    }
}
