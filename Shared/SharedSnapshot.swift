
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
/// 运行环境：LC guest 里 Bundle.main 是宿主 LiveContainer 的，
/// bundle ID 不是 com.ksi.wangsu 开头。真装版（含小组件扩展）才是。
/// LC 里实时活动/小组件/App Group 都没注册，碰了轻则报错重则杀进程，
/// 必须先判环境再决定开什么。
enum RuntimeEnvironment {
    static var isLiveContainerGuest: Bool {
        let bid = Bundle.main.bundleIdentifier ?? ""
        if bid.hasPrefix("com.ksi.wangsu") { return false }
        return true
    }
}
enum SharedStore {
    /// entitlements 里声明的原始组名。SideStore 免费账号重签名会把实际
    /// App Group 改成 group.com.ksi.wangsu.<TEAMID> 并写进 Info.plist 的
    /// ALTAppGroups（同幻音坊小组件踩过的坑）：只认写死组名的话主 App
    /// 写不进、小组件永远读不到。所以按 ALTAppGroups → bundle ID 推导
    /// 带 Team 后缀 → 原始组名 解析候选，只碰 containerURL 非 nil 的
    /// 已授权组（未授权 suite 部分签名组合下访问会杀进程）。
    static let declaredGroupID = "group.com.ksi.wangsu"
    static let key = "wangsu.snapshot"
    static var candidateGroupIDs: [String] {
        var candidates: [String] = []
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates.append(contentsOf: groups)
        }
        if let bundleID = Bundle.main.bundleIdentifier {
            var base = bundleID
            if base.hasSuffix(".widget") { base = String(base.dropLast(".widget".count)) }
            let prefix = "com.ksi.wangsu"
            if base.hasPrefix(prefix + ".") {
                let team = String(base.dropFirst(prefix.count + 1))
                if !team.isEmpty && !team.contains(".") {
                    candidates.append("\(declaredGroupID).\(team)")
                }
            }
            candidates.append("group.\(base)")
        }
        candidates.append(declaredGroupID)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }
    private static var authorizedDefaults: [UserDefaults] {
        candidateGroupIDs
            .filter { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
            .compactMap { UserDefaults(suiteName: $0) }
    }
    static func save(_ s: SharedSnapshot) {
        // LC guest 没有自己的 App Group 授权，每秒探 containerURL
        // 可能被沙盒拒绝甚至杀进程，直接跳过（小组件本来就读不到）
        if RuntimeEnvironment.isLiveContainerGuest { return }
        guard let data = try? JSONEncoder().encode(s) else { return }
        for d in authorizedDefaults { d.set(data, forKey: key) }
    }
    static func load() -> SharedSnapshot {
        var best: SharedSnapshot?
        for d in authorizedDefaults {
            guard let data = d.data(forKey: key),
                  let s = try? JSONDecoder().decode(SharedSnapshot.self, from: data) else { continue }
            if best == nil || s.updatedAt > best!.updatedAt { best = s }
        }
        return best ?? SharedSnapshot()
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
    /// 紧凑网速格式（灵动岛/悬浮窗/小组件/主界面共用，无箭头、无空格）：
    /// 小于 1K 直接隐藏（返回空串，不显示 --，用户 2026-12-21 明确要求）；
    /// 几百 K 整数如 850K/s；M 一位小数去尾零，如 1M/s、1.2M/s、15M/s。
    /// 调用方拿到空串要整侧不画，只剩一侧时居中显示。
    static func compact(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return "" }
        let kb = bytesPerSec / 1024
        if kb.rounded() < 1000 { return String(format: "%.0fK/s", kb) }
        let mb = kb / 1024
        if (mb * 10).rounded() / 10 < 1000 { return trim(mb) + "M/s" }
        return trim(mb / 1024) + "G/s"
    }
    private static func trim(_ v: Double) -> String {
        var t = String(format: "%.1f", v)
        if t.hasSuffix(".0") { t = String(t.dropLast(2)) }
        return t
    }
    static func speed(_ bytesPerSec: Double, mbps: Bool) -> String {
        if bytesPerSec < 1024 { return "" }
        if mbps {
            let v = bytesPerSec * 8 / 1_000_000
            return v >= 100 ? String(format: "%.0fMbps", v) : trim(v) + "Mbps"
        }
        return compact(bytesPerSec)
    }
    /// 主界面专用：小于 1K 也显示 0K/s，主界面不能空白
    /// （岛/悬浮/小组件仍用 compact/speed 的小于 1K 隐藏规则）
    static func speedAlways(_ bytesPerSec: Double, mbps: Bool) -> String {
        let t = speed(bytesPerSec, mbps: mbps)
        return t.isEmpty ? (mbps ? "0Mbps" : "0K/s") : t
    }
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        if b < 1024*1024 { return String(format: "%.1f KB", b/1024) }
        if b < 1024*1024*1024 { return String(format: "%.1f MB", b/1024/1024) }
        return String(format: "%.2f GB", b/1024/1024/1024)
    }
}
