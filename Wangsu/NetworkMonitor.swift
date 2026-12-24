
import Foundation
import Darwin
import Network
import Combine
import AVFoundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import WidgetKit

struct InterfaceCounters: Codable {
    var received: UInt32 = 0
    var sent: UInt32 = 0
}
struct TodayTraffic: Codable {
    var day: String = ""
    var wifiDown: Double = 0
    var wifiUp: Double = 0
    var cellDown: Double = 0
    var cellUp: Double = 0
}

@MainActor
final class NetworkMonitor: ObservableObject {
    @Published var downRate: Double = 0
    @Published var upRate: Double = 0
    @Published var wifiDownRate: Double = 0
    @Published var wifiUpRate: Double = 0
    @Published var cellDownRate: Double = 0
    @Published var cellUpRate: Double = 0
    @Published var vpnDownRate: Double = 0
    @Published var vpnUpRate: Double = 0
    @Published var networkName: String = "检测中"
    @Published var historyDown: [Double] = []
    @Published var historyUp: [Double] = []
    @Published var peakDown: Double = 0
    @Published var peakUp: Double = 0
    @Published var sessionDown: Double = 0
    @Published var sessionUp: Double = 0
    @Published var today = TodayTraffic()
    @Published var liveActivityOn: Bool = false
    @Published var liveActivityError: String?
    /// 数据中心诊断行：活动状态/上次更新/频繁更新开关，岛不显示时截图看这里
    @Published var liveActivityDiag: String = "灵动岛状态：未开启"
    /// LC guest 标记 + 网卡诊断（界面显示，空白时一眼看出卡在哪）
    let isLiveContainer = RuntimeEnvironment.isLiveContainerGuest
    @Published var counterDiag: String = "网卡计数：检测中"
    @Published var pipDiag: String = ""
    @Published var islandDiag: String = ""
    /// 借正在播放占灵动岛挂后台（LC 里也能用）
    let island = NowPlayingIsland()
    @Published var islandOn: Bool = false
    /// 画中画悬浮窗：小窗显示网速，可拖动缩放，切别的 App 也能看；
    /// 占用画中画，跟视频类 App 的画中画冲突
    let pip = PiPWindow()
    @Published var pipOn: Bool = false
    var islandMbps: Bool = false
    /// 允许其他软件同时播放：默认开，无声音频混音不抢抖音等软件的音频
    var mixWithOthers: Bool = WangsuAudioSession.savedMixWithOthers {
        didSet {
            island.mixWithOthers = mixWithOthers
            pip.mixWithOthers = mixWithOthers
            island.applyMixWithOthersSetting()
            pip.applyMixWithOthersSetting()
        }
    }
    /// 用户想要的状态（持久化）：默认只开真装版灵动岛（Live Activity，
    /// 不抢正在播放）；正在播放岛默认关（会抢播放位置），悬浮窗可选
    /// 默认关。用户手动开关哪个，下次打开按上次状态。
    private var wantIsland: Bool {
        get { UserDefaults.standard.object(forKey: "wangsu.wantIsland") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "wangsu.wantIsland") }
    }
    private var wantPiP: Bool {
        get { UserDefaults.standard.object(forKey: "wangsu.wantPiP") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "wangsu.wantPiP") }
    }
    private var wantLiveActivity: Bool {
        get { UserDefaults.standard.object(forKey: "wangsu.wantLiveActivity") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wangsu.wantLiveActivity") }
    }
    private var didAutoStart = false
    /// Live Activity 看门狗：上次成功发出更新/上次重启时间
    private var lastLiveUpdateAt = Date.distantPast
    private var lastLiveRestartAt = Date.distantPast
    private var liveRestarting = false
    /// 只为真装岛保活的无声混音引擎（不写正在播放信息，不抢播放）
    private let keepaliveEngine = AVAudioEngine()
    private let keepaliveNode = AVAudioPlayerNode()
    private var keepaliveOn = false
    private var tickCount = 0
    private var lastTickAt = Date.distantPast
    private var backupTimer: DispatchSourceTimer?
    /// 真装版灵动岛数字大小/透明度，跟设置页滑杆同步
    var liveFontScale: Double = 1.0
    var liveOpacity: Double = 1.0
    /// 真装版灵动岛显示模式，跟设置同步
    var liveDisplayMode: SpeedDisplayMode = .both
    /// 真装版灵动岛上传/下载数字颜色，跟设置同步
    var liveUpColorHex: String = SpeedColor.defaultUpHex
    var liveDownColorHex: String = SpeedColor.defaultDownHex

    var refreshInterval: Double = 1.0 { didSet { restartTimer() } }
    private var timer: Timer?
    private var lastCounters: [String: InterfaceCounters] = [:]
    private var lastTime: Date?
    /// 峰值滑动窗口样本（物理网卡字节增量）：峰值至少按 1 秒
    /// 滑动平均算，不拿单拍瞬时值当峰值，免得短间隔一拍把
    /// 峰值冲虚高。LC 版和真装版共用同一套口径。
    private var peakSamples: [(start: Date, end: Date, down: Double, up: Double)] = []
    private let pathMonitor = NWPathMonitor()
    private var fpsValue: Double = 0
    #if canImport(ActivityKit)
    private var activity: Activity<SpeedActivityAttributes>?
    private var lastLiveTextKey = ""
    private var lastLiveSentAt = Date.distantPast
    #endif

    init() {
        loadToday()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let name: String
            if path.status != .satisfied { name = "无网络" }
            else if path.usesInterfaceType(.wifi) { name = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { name = "蜂窝数据" }
            else if path.usesInterfaceType(.wiredEthernet) { name = "有线" }
            else { name = "其他" }
            Task { @MainActor in self?.networkName = name }
        }
        pathMonitor.start(queue: DispatchQueue(label: "wangsu.path"))
        // 启动时把软件关闭期间的流量补进今日统计（计数器没重置时）
        let now = Self.readCounters()
        accumulateClosedPeriod(now: now)
        lastCounters = now
        lastTime = Date()
        saveLastCounters(now)
        island.valueProvider = { [weak self] in
            guard let self else { return (down: 0, up: 0, fps: 0, network: "", mbps: false) }
            return (down: self.downRate, up: self.upRate, fps: self.fpsValue,
                    network: self.networkName, mbps: self.islandMbps)
        }
        pip.valueProvider = island.valueProvider
        island.mixWithOthers = mixWithOthers
        pip.mixWithOthers = mixWithOthers
        // 一次性迁移到新默认：只开真装岛，正在播放岛/悬浮窗关掉，
        // 免得旧版默认全开存下的状态继续抢播放。之后用户手动开的保留。
        if !UserDefaults.standard.bool(forKey: "wangsu.defaultLAOnlyV1") {
            UserDefaults.standard.set(true, forKey: "wangsu.defaultLAOnlyV1")
            wantIsland = false
            wantPiP = false
            wantLiveActivity = true
        }
        restartTimer()
        // 备用心跳：RunLoop 定时器在后台可能被系统合并/拖慢，
        // DispatchSourceTimer 兜底，主循环超 2 秒没跑就补一拍，
        // 免得岛/悬浮/实时活动数字冻住。
        let bt = DispatchSource.makeTimerSource(queue: .main)
        bt.schedule(deadline: .now() + 1, repeating: 1)
        bt.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if Date().timeIntervalSince(self.lastTickAt) > 2 { self.tick() }
            }
        }
        bt.resume()
        backupTimer = bt
    }

    /// 开/关灵动岛挂后台（正在播放办法）。开启后切到别的 App，
    /// 灵动岛歌名位置每秒显示网速；会占用正在播放，跟听歌冲突。
    func toggleIsland() {
        if island.isOn {
            island.stop()
            // 封面岛关了恢复混音，悬浮窗保活不再抢抖音
            pip.applyMixWithOthersSetting()
            wantIsland = false
            if isLiveContainer { UserDefaults.standard.set(true, forKey: "wangsu.lcIslandOff") }
        } else {
            wantIsland = true
            if isLiveContainer { UserDefaults.standard.set(false, forKey: "wangsu.lcIslandOff") }
            island.start()
            if island.isOn { island.updateNowPlaying() }
        }
        islandOn = island.isOn
    }
    func startIslandIfWanted() {
        guard wantIsland, !island.isOn else { return }
        island.start()
        if island.isOn { island.updateNowPlaying() }
        islandOn = island.isOn
    }

    /// 开/关画中画悬浮窗。开启后小窗显示网速，可拖动缩放，
    /// 切到别的 App 也能看；占用画中画，跟视频画中画冲突。
    func togglePiP() {
        if pip.isOn {
            pip.stop()
            wantPiP = false
            if isLiveContainer { UserDefaults.standard.set(true, forKey: "wangsu.lcPiPOff") }
        } else {
            wantPiP = true
            if isLiveContainer { UserDefaults.standard.set(false, forKey: "wangsu.lcPiPOff") }
            pip.start()
        }
        pipOn = pip.isOn
    }
    func startPiPIfWanted() {
        guard wantPiP, !pip.isOn else { return }
        pip.start()
        pipOn = pip.isOn
    }

    /// 一键开启：只开真装灵动岛（不抢正在播放）；正在播放岛若开着
    /// 顺手关掉，悬浮窗保持用户自己的选择（可选，单独按钮开关）。
    func startAll() {
        if isLiveContainer {
            // LC 默认只开悬浮窗（混音不抢音频）；封面岛手动开，
            // 它占正在播放会暂停抖音等其他软件
            if !pip.isOn { togglePiP() }
            return
        }
        wantLiveActivity = true
        if island.isOn { toggleIsland() }
        wantIsland = false
        startLiveActivityIfWanted()
        ensureBackgroundKeepalive()
    }
    var allOn: Bool { isLiveContainer ? pipOn : liveActivityOn }
    /// 打开软件自动开启（每进程一次），按用户上次想要的状态。
    func autoStartIfNeeded() {
        guard !didAutoStart else { return }
        didAutoStart = true
        if isLiveContainer {
            // LC 里真装岛/小组件用不了。默认只自动开悬浮窗（混音，
            // 不暂停抖音）；封面岛占正在播放、非混音会暂停其他软件，
            // 改手动开，永不自动开（用户反馈占用音频用不了其他的）。
            // 上岛后切混音保不住正在播放（WWDC22 非混音才有资格），
            // 没有可靠办法两全，只能二选一。
            liveActivityDiag = "LC 版：默认悬浮窗，封面岛手动开（会暂停其他软件）"
            if !UserDefaults.standard.bool(forKey: "wangsu.lcPiPOff") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    if !self.pip.isOn { self.togglePiP() }
                }
            }
            return
        }
        adoptExistingLiveActivity()
        if wantLiveActivity { startLiveActivityIfWanted() }
        ensureBackgroundKeepalive()
        if wantPiP { startPiPIfWanted() }
        if wantIsland {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.startIslandIfWanted()
            }
        }
    }

    func setFPS(_ v: Double) { fpsValue = v }

    private func restartTimer() {
        timer?.invalidate()
        // 灵动岛要每秒更新：主循环间隔封顶 1 秒（设置选 2 秒时
        // 界面数字也按 1 秒走，免得岛上数字一会卡住不动）
        let t = Timer(timeInterval: min(refreshInterval, 1.0), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 网卡口径（2026-12-25 修测速不准）：总数只认 en0（Wi-Fi）
    /// 和 pdp_ip0（蜂窝）两个物理网卡。utun/ipsec/ppp 隧道只单独
    /// 显示、绝不进总数和峰值——隧道里跑的就是物理网卡上那份流量，
    /// 再算一次等于重复计数（截图总下载 7.6M/s 正好等于隧道数、
    /// 蜂窝只有 3.9M/s，就是旧版取 max(物理, 隧道) 顶出来的；
    /// 且所有 utun* 全加还会把多个隧道接口叠起来）。
    /// en1 等其他 en 接口、lo0、awdl0、llw0、pdp_ip1 等一律 other，
    /// 不进任何统计，免得隔空投送/回环/副卡流量污染总数。
    static func category(of name: String) -> String {
        if name == "en0" { return "wifi" }
        if name == "pdp_ip0" { return "cell" }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") { return "vpn" }
        return "other"
    }

    static func readCounters() -> [String: InterfaceCounters] {
        var result: [String: InterfaceCounters] = [:]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let name = String(cString: p.pointee.ifa_name)
            if let addr = p.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = p.pointee.ifa_data {
                let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                var c = result[name] ?? InterfaceCounters()
                c.received = data.ifi_ibytes
                c.sent = data.ifi_obytes
                result[name] = c
            }
            ptr = p.pointee.ifa_next
        }
        return result
    }

    /// 峰值更新：把最近样本往回累到覆盖时长 ≥1 秒为止，
    /// 用这段窗口的平均速率候选峰值；窗口还凑不满 1 秒
    /// （刚启动第一拍）先不记。后台挂起回来 dt 很大时，
    /// 单样本就是长窗口平均，不会冲出假峰值。
    private func updatePeak(windowStart: Date, windowEnd: Date,
                            downBytes: Double, upBytes: Double) {
        peakSamples.append((start: windowStart, end: windowEnd,
                            down: downBytes, up: upBytes))
        // 只留最近几秒样本，够凑 1 秒窗口即可
        peakSamples.removeAll { $0.end < windowEnd.addingTimeInterval(-3) }
        var downSum = 0.0, upSum = 0.0
        var coveredFrom: Date?
        for s in peakSamples.reversed() {
            downSum += s.down; upSum += s.up
            coveredFrom = s.start
            if windowEnd.timeIntervalSince(s.start) >= 1.0 { break }
        }
        guard let from = coveredFrom else { return }
        let span = windowEnd.timeIntervalSince(from)
        guard span >= 1.0 else { return }
        peakDown = max(peakDown, downSum / span)
        peakUp = max(peakUp, upSum / span)
    }

    private func delta(_ new: UInt32, _ old: UInt32) -> Double {
        // 32 位计数器回绕处理；异常大值（重启/重置）丢弃
        let d = new &- old
        if d > 2_000_000_000 { return 0 }
        return Double(d)
    }

    private func tick() {
        // 两路定时器撞车时别重复算（间隔太短数字会乱跳）
        if Date().timeIntervalSince(lastTickAt) < 0.35 { return }
        lastTickAt = Date()
        let now = Self.readCounters()
        let t = Date()
        let dt = max(0.1, t.timeIntervalSince(lastTime ?? t))
        var sums: [String: (down: Double, up: Double)] = [:]
        for (name, c) in now {
            guard let old = lastCounters[name] else { continue }
            let cat = Self.category(of: name)
            var s = sums[cat] ?? (0, 0)
            s.down += delta(c.received, old.received)
            s.up += delta(c.sent, old.sent)
            sums[cat] = s
        }
        let wifi = sums["wifi"] ?? (0, 0)
        let cell = sums["cell"] ?? (0, 0)
        let vpn = sums["vpn"] ?? (0, 0)
        wifiDownRate = wifi.down / dt; wifiUpRate = wifi.up / dt
        cellDownRate = cell.down / dt; cellUpRate = cell.up / dt
        vpnDownRate = vpn.down / dt; vpnUpRate = vpn.up / dt
        // 总网速只算物理网卡 en0+pdp_ip0。隧道流量本来就走在物理
        // 网卡上，旧版取 max(物理, 隧道) 会把总数字顶成隧道数
        // （截图总下载=隧道 7.6M/s、蜂窝 3.9M/s），峰值也跟着虚高
        // （20.7M/s 疑似多隧道叠加）。隧道行保留单独显示供对照，
        // 不进总数、不进峰值、不进历史曲线。
        downRate = wifiDownRate + cellDownRate
        upRate = wifiUpRate + cellUpRate
        updatePeak(windowStart: t.addingTimeInterval(-dt), windowEnd: t,
                   downBytes: wifi.down + cell.down,
                   upBytes: wifi.up + cell.up)
        sessionDown += wifi.down + cell.down
        sessionUp += wifi.up + cell.up
        rollDayIfNeeded()
        today.wifiDown += wifi.down; today.wifiUp += wifi.up
        today.cellDown += cell.down; today.cellUp += cell.up
        saveToday()
        historyDown.append(downRate); historyUp.append(upRate)
        if historyDown.count > 120 { historyDown.removeFirst(historyDown.count - 120) }
        if historyUp.count > 120 { historyUp.removeFirst(historyUp.count - 120) }
        lastCounters = now; lastTime = t
        saveLastCounters(now)
        let counted = ["en0", "pdp_ip0"].filter { now[$0] != nil }
        let tunnels = now.keys.filter { Self.category(of: $0) == "vpn" }.sorted()
        counterDiag = now.isEmpty
            ? "网卡计数：读不到网卡（LC 里若一直这样，截图发我）"
            : "网卡计数：正常（总数只算 \(counted.isEmpty ? "无 en0/pdp_ip0" : counted.joined(separator: "+"))"
              + (tunnels.isEmpty ? "" : "，隧道 \(tunnels.joined(separator: "/")) 单独显示不进总数")
              + "）· \(isLiveContainer ? "LC 版" : "真装版")"
        if !isLiveContainer { SharedStore.save(SharedSnapshot(downBytesPerSec: downRate, upBytesPerSec: upRate,
            networkName: networkName,
            todayDown: today.wifiDown + today.cellDown,
            todayUp: today.wifiUp + today.cellUp, updatedAt: t)) }
        tickCount += 1
        if !isLiveContainer, tickCount % 5 == 0 {
            WidgetCenter.shared.reloadTimelines(ofKind: "WangsuWidget")
        }
        if !isLiveContainer { updateLiveActivity() }
        ensureBackgroundKeepalive()
        // 单一主循环驱动三处刷新：后台各自定时器被拖慢/停掉时，
        // 只要主循环还活着（无声音频保活），岛/悬浮数字就继续更新
        if island.isOn { island.ensureKeepalive(); island.updateNowPlaying() }
        if pip.isOn { pip.poke() }
        if islandOn != island.isOn { islandOn = island.isOn }
        if pipOn != pip.isOn { pipOn = pip.isOn }
        pipDiag = pip.diagMessage ?? ""
        islandDiag = island.diagMessage ?? ""
    }

    // MARK: 今日统计持久化
    private func dayString(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    private func loadToday() {
        if let data = UserDefaults.standard.data(forKey: "wangsu.today"),
           let t = try? JSONDecoder().decode(TodayTraffic.self, from: data), t.day == dayString() {
            today = t
        } else {
            today = TodayTraffic(day: dayString())
        }
    }
    private func rollDayIfNeeded() {
        if today.day != dayString() { today = TodayTraffic(day: dayString()) }
    }
    private func saveToday() {
        if let data = try? JSONEncoder().encode(today) {
            UserDefaults.standard.set(data, forKey: "wangsu.today")
        }
    }
    private func saveLastCounters(_ c: [String: InterfaceCounters]) {
        if let data = try? JSONEncoder().encode(c) {
            UserDefaults.standard.set(data, forKey: "wangsu.lastCounters")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "wangsu.lastCountersAt")
        }
    }
    private func accumulateClosedPeriod(now: [String: InterfaceCounters]) {
        guard let data = UserDefaults.standard.data(forKey: "wangsu.lastCounters"),
              let old = try? JSONDecoder().decode([String: InterfaceCounters].self, from: data) else { return }
        let at = UserDefaults.standard.double(forKey: "wangsu.lastCountersAt")
        guard at > 0, dayString(Date(timeIntervalSince1970: at)) == dayString() else { return }
        for (name, c) in now {
            guard let o = old[name] else { continue }
            let dDown = delta(c.received, o.received)
            let dUp = delta(c.sent, o.sent)
            if dDown > 50_000_000_000 || dUp > 50_000_000_000 { continue }
            switch Self.category(of: name) {
            case "wifi": today.wifiDown += dDown; today.wifiUp += dUp
            case "cell": today.cellDown += dDown; today.cellUp += dUp
            default: break
            }
        }
        saveToday()
    }
    func resetToday() {
        today = TodayTraffic(day: dayString()); saveToday()
    }

    // MARK: Live Activity（灵动岛/锁屏）
    /// 软件重开后接管系统里还活着的实时活动，别重复开/误以为没开。
    func adoptExistingLiveActivity() {
        #if canImport(ActivityKit)
        guard activity == nil else { return }
        // 只接管还活着的（active/stale）；ended/dismissed 的残留别接管，
        // 否则界面显示已开启、岛上其实什么都没有（用户截图就是这样）
        let existing = Activity<SpeedActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
        if let first = existing.first {
            activity = first
            liveActivityOn = true
            liveActivityError = nil
            observeLiveActivity(first)
            for extra in existing.dropFirst() {
                Task { await extra.end(nil, dismissalPolicy: .immediate) }
            }
            updateLiveActivity()
        }
        #endif
    }
    func startLiveActivityIfWanted() {
        guard wantLiveActivity, !liveActivityOn else { return }
        adoptExistingLiveActivity()
        if !liveActivityOn { toggleLiveActivity() }
    }
    func toggleLiveActivity() {
        if isLiveContainer {
            liveActivityError = nil // LC 版不显示真装版报错，静默改用悬浮窗
            if !pip.isOn { togglePiP() }
            return
        }
        #if canImport(ActivityKit)
        if liveActivityOn {
            let a = activity; activity = nil; liveActivityOn = false
            wantLiveActivity = false
            stopBackgroundKeepalive()
            Task { await a?.end(nil, dismissalPolicy: .immediate) }
        } else {
            wantLiveActivity = true
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                liveActivityError = "真装版灵动岛没开：去设置 > 网速 > 实时活动 打开"
                liveActivityOn = false
                return
            }
            DeviceOrientationMonitor.shared.start()
            let attrs = SpeedActivityAttributes(title: "实时网速")
            let state = SpeedActivityAttributes.ContentState(
                downBytesPerSec: downRate, upBytesPerSec: upRate,
                networkName: networkName, fps: fpsValue, updatedAt: Date(),
                fontScale: liveFontScale, opacity: liveOpacity,
                displayMode: liveDisplayMode, hidden: island.isLandscapeNow,
            upColorHex: liveUpColorHex, downColorHex: liveDownColorHex)
            do {
                activity = try Activity.request(attributes: attrs,
                    content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)),
                    pushType: nil)
                liveActivityOn = true
                liveActivityError = nil
                lastLiveUpdateAt = Date()
                if let a = activity { observeLiveActivity(a) }
                refreshLiveDiag()
                ensureBackgroundKeepalive()
            } catch {
                liveActivityOn = false
                liveActivityError = "真装版灵动岛开启失败：\(error.localizedDescription)"
            }
        }
        #endif
    }
    func refreshLiveActivity() { updateLiveActivity(force: true) }
    private func liveState() -> SpeedActivityAttributes.ContentState {
        SpeedActivityAttributes.ContentState(
            downBytesPerSec: downRate, upBytesPerSec: upRate,
            networkName: networkName, fps: fpsValue, updatedAt: Date(),
            fontScale: liveFontScale, opacity: liveOpacity,
            displayMode: liveDisplayMode, hidden: island.isLandscapeNow,
            upColorHex: liveUpColorHex, downColorHex: liveDownColorHex)
    }
    private func updateLiveActivity(force: Bool = false) {
        #if canImport(ActivityKit)
        // 活动被系统结束/用户划掉后自动重开，别冻在旧数字上
        if liveActivityOn, let a = activity,
           a.activityState == .ended || a.activityState == .dismissed {
            activity = nil; liveActivityOn = false
            if wantLiveActivity { toggleLiveActivity() }
            return
        }
        guard liveActivityOn, let a = activity else { refreshLiveDiag(); return }
        // 不再因内容超 5 秒没变就结束重开：每秒更新会撞系统频繁更新
        // 预算被限流，content 看起来没变就重启，结果岛反复自己关闭
        // （用户报的）。只继续发更新，staleDate 放宽到 60 秒，
        // 限流时岛上保留旧数字而不是变空/消失。
        // 卡屏限流：每秒硬推会撞系统频繁更新预算被限流，岛冻在旧数字。
        // 只在显示文字/设置真正变化时推，且最快 2 秒一次；保活每拍检查。
        ensureBackgroundKeepalive()
        let key = [FormatSpeed.compact(upRate), FormatSpeed.compact(downRate),
                   networkName, String(liveFontScale), String(liveOpacity),
                   String(liveDisplayMode.rawValue), String(island.isLandscapeNow),
                   liveUpColorHex, liveDownColorHex].joined(separator: "|")
        let now = Date()
        guard force || (key != lastLiveTextKey && now.timeIntervalSince(lastLiveSentAt) >= 2) else { return }
        lastLiveTextKey = key
        lastLiveSentAt = now
        let state = liveState()
        lastLiveUpdateAt = now
        refreshLiveDiag()
        Task { await a.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60))) }
        #endif
    }
    #if canImport(ActivityKit)
    private var observedActivityID: String?
    /// 监听系统把活动结束/划掉，及时更新诊断并按想要状态重开（冷却防循环）
    private func observeLiveActivity(_ a: Activity<SpeedActivityAttributes>) {
        guard observedActivityID != a.id else { return }
        observedActivityID = a.id
        Task { @MainActor in
            for await state in a.activityStateUpdates {
                guard self.activity?.id == a.id else { break }
                self.refreshLiveDiag()
                if state == .ended || state == .dismissed {
                    self.activity = nil
                    self.liveActivityOn = false
                    self.observedActivityID = nil
                    if self.wantLiveActivity,
                       Date().timeIntervalSince(self.lastLiveRestartAt) > 10 {
                        self.lastLiveRestartAt = Date()
                        self.toggleLiveActivity()
                    }
                    break
                }
            }
        }
    }
    private func refreshLiveDiag() {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        var freq = "频繁更新未知"
        if #available(iOS 17.2, *) {
            freq = ActivityAuthorizationInfo().frequentPushesEnabled ? "频繁更新开" : "频繁更新关（设置>网速>实时活动里打开更跟手）"
        }
        if let a = activity {
            liveActivityDiag = "灵动岛状态：\(a.activityState) · 上次更新 \(f.string(from: lastLiveUpdateAt)) · \(freq)"
        } else {
            liveActivityDiag = "灵动岛状态：未开启 · \(freq)"
        }
    }
    private func restartLiveActivity(_ old: Activity<SpeedActivityAttributes>) {
        liveRestarting = true
        lastLiveRestartAt = Date()
        activity = nil
        Task { @MainActor in
            await old.end(nil, dismissalPolicy: .immediate)
            self.liveRestarting = false
            guard self.wantLiveActivity else { self.liveActivityOn = false; return }
            // toggleLiveActivity 靠 liveActivityOn 判断开关，先置 false 再开
            self.liveActivityOn = false
            self.toggleLiveActivity()
        }
    }
    #endif

    // MARK: 后台保活（只在需要时）
    /// 真装岛本身不保活进程：切后台进程被挂起，每秒更新就停了，
    /// 岛上数字冻住（用户报的「一会卡死」）。所以真装岛开着、且
    /// 正在播放岛和悬浮窗都没开（它俩自带保活）时，循环无声音频
    /// 保活：混音模式、不写正在播放信息，不抢抖音/听歌的播放位置。
    func ensureBackgroundKeepalive() {
        let needed = !isLiveContainer && liveActivityOn && wantLiveActivity && !island.isOn && !pip.isOn
        if needed {
            if keepaliveOn, keepaliveEngine.isRunning, keepaliveNode.isPlaying { return }
            WangsuAudioSession.activate(mixWithOthers: true)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)
            else { return }
            buffer.frameLength = 44100
            if let channels = buffer.floatChannelData {
                for ch in 0..<Int(format.channelCount) {
                    memset(channels[ch], 0, 44100 * MemoryLayout<Float>.stride)
                }
            }
            if keepaliveNode.engine == nil {
                keepaliveEngine.attach(keepaliveNode)
                keepaliveEngine.connect(keepaliveNode, to: keepaliveEngine.mainMixerNode, format: format)
            }
            keepaliveEngine.mainMixerNode.outputVolume = 0
            if !keepaliveEngine.isRunning { try? keepaliveEngine.start() }
            keepaliveNode.stop()
            keepaliveNode.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            keepaliveNode.play()
            keepaliveOn = true
        } else if keepaliveOn {
            stopBackgroundKeepalive()
        }
    }
    private func stopBackgroundKeepalive() {
        keepaliveOn = false
        keepaliveNode.stop()
        keepaliveEngine.stop()
        // 不停用音频会话：悬浮窗/正在播放岛可能正用同一会话保活
    }
}
