import SwiftUI
import UIKit

enum AppVersion {
    // 规则同幻音坊：每次改代码推送，同步更新版本号（北京时间 年月日-时分），显示在设置底部
    static let display = "v1.0.20261225-0353"
}

struct ContentView: View {
    @StateObject private var net = NetworkMonitor()
    @StateObject private var fpsMon = FPSMonitor()
    @StateObject private var sys = SystemMonitor()
    @AppStorage("wangsu.mbps") private var useMbps = false
    @AppStorage("wangsu.showVPN") private var showVPN = true
    @AppStorage("wangsu.interval") private var interval = 1.0
    @AppStorage("wangsu.islandFontScale") private var islandFontScale = 1.0
    @AppStorage("wangsu.islandOpacity") private var islandOpacity = 1.0
    @AppStorage("wangsu.displayMode") private var displayModeRaw = SpeedDisplayMode.both.rawValue
    @AppStorage("wangsu.upColorHex") private var upColorHex = SpeedColor.defaultUpHex
    @AppStorage("wangsu.downColorHex") private var downColorHex = SpeedColor.defaultDownHex
    @AppStorage("wangsu.pipWidthPercentV3") private var pipWidthPercent = 0.45
    @AppStorage("wangsu.pipHeightRatioV3") private var pipHeightRatio = 0.42
    @AppStorage("wangsu.pipFontScaleV2") private var pipFontScale = 1.25
    @AppStorage("wangsu.pipBackgroundOpacity") private var pipBackgroundOpacity = 1.0
    @State private var pipRestartTask: Task<Void, Never>?
    @AppStorage("wangsu.mixWithOthers") private var mixWithOthers = true

    var body: some View {
        TabView {
            dataCenterPage.tabItem { Label("数据中心", systemImage: "gauge.with.dots.needle.50percent") }
            speedTestPage.tabItem { Label("网速测试", systemImage: "speedometer") }
            wifiPage.tabItem { Label("Wi-Fi信号", systemImage: "wifi") }
            statsPage.tabItem { Label("流量统计", systemImage: "chart.bar.fill") }
            settingsPage.tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            fpsMon.start()
            sys.start()
            net.refreshInterval = interval
            net.islandMbps = useMbps
            net.island.fontScale = islandFontScale
            net.island.opacity = islandOpacity
            net.liveFontScale = islandFontScale
            net.liveOpacity = islandOpacity
            let mode = SpeedDisplayMode(rawValue: displayModeRaw) ?? .both
            net.island.displayMode = mode
            net.liveDisplayMode = mode
            net.island.upColorHex = upColorHex
            net.island.downColorHex = downColorHex
            net.pip.fontScale = pipFontScale
            net.pip.opacity = islandOpacity
            net.pip.displayMode = mode
            net.pip.upColorHex = upColorHex
            net.pip.downColorHex = downColorHex
            net.pip.backgroundOpacity = pipBackgroundOpacity
            net.pip.widthPercent = pipWidthPercent
            net.pip.heightRatio = pipHeightRatio
            net.mixWithOthers = mixWithOthers
            net.liveUpColorHex = upColorHex
            net.liveDownColorHex = downColorHex
            // 打开就自动开启灵动岛+悬浮窗（按上次想要的状态，默认全开）
            net.autoStartIfNeeded()
        }
        .onChange(of: fpsMon.fps) { _, v in net.setFPS(v) }
        .onChange(of: interval) { _, v in net.refreshInterval = v }
        .onChange(of: useMbps) { _, v in net.islandMbps = v }
        .onChange(of: islandFontScale) { _, v in net.island.fontScale = v; net.island.refreshArtwork(); net.liveFontScale = v; net.refreshLiveActivity() }
        .onChange(of: islandOpacity) { _, v in net.island.opacity = v; net.island.refreshArtwork(); net.liveOpacity = v; net.refreshLiveActivity(); net.pip.opacity = v; net.pip.refresh() }
        .onChange(of: displayModeRaw) { _, v in
            let mode = SpeedDisplayMode(rawValue: v) ?? .both
            net.island.displayMode = mode; net.island.refreshArtwork()
            net.liveDisplayMode = mode; net.refreshLiveActivity()
            net.pip.displayMode = mode; net.pip.refresh()
        }
        .onChange(of: upColorHex) { _, v in
            net.island.upColorHex = v; net.island.refreshArtwork()
            net.liveUpColorHex = v; net.refreshLiveActivity()
            net.pip.upColorHex = v; net.pip.refresh()
        }
        .onChange(of: downColorHex) { _, v in
            net.island.downColorHex = v; net.island.refreshArtwork()
            net.liveDownColorHex = v; net.refreshLiveActivity()
            net.pip.downColorHex = v; net.pip.refresh()
        }
        .onChange(of: pipWidthPercent) { _, v in net.pip.widthPercent = v; schedulePiPRestart() }
        .onChange(of: pipHeightRatio) { _, v in net.pip.heightRatio = v; schedulePiPRestart() }
        .onChange(of: pipFontScale) { _, v in net.pip.fontScale = v; net.pip.refresh() }
        .onChange(of: pipBackgroundOpacity) { _, v in net.pip.backgroundOpacity = v; net.pip.refresh() }
        .onChange(of: mixWithOthers) { _, v in net.mixWithOthers = v }
    }

    /// 滑杆拖动防抖：停手 0.8 秒后悬浮窗开着就自动重启按新尺寸开
    private func schedulePiPRestart() {
        pipRestartTask?.cancel()
        pipRestartTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            net.pip.restartIfOn()
        }
    }
    /// 设置页实时预览：按滑杆比例画悬浮窗样子（左上传右下载示例数字）
    private var pipPreview: some View {
        GeometryReader { geo in
            let w = geo.size.width * CGFloat(pipWidthPercent)
            // 预览跟实际一致：系统画中画最小高度约 64pt，太扁会被拉长，
            // 实际高度比例有下限（同 PiPWindow.effectiveHeightRatio）
            let effRatio = min(0.85, max(min(max(pipHeightRatio, 0.15), 0.60), 64.0 / max(Double(UIScreen.main.bounds.width) * pipWidthPercent, 1)))
            let h = max(w * CGFloat(effRatio), 52)
            ZStack {
                // 预览底下垫渐变，拖背景透明度能直接看出背景变淡
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [.purple, .blue, .teal], startPoint: .leading, endPoint: .trailing))
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(red: 0.02, green: 0.06, blue: 0.10).opacity(pipBackgroundOpacity))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.25)))
                HStack(spacing: 12) {
                    Text("850K/s").foregroundStyle(Color(speedHex: upColorHex))
                    Text("1.2M/s").foregroundStyle(Color(speedHex: downColorHex))
                }
                .font(.system(size: max(10, h * 0.34 * CGFloat(pipFontScale)), weight: .bold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.3)
                .opacity(islandOpacity)
            }
            .frame(width: w, height: h)
            .frame(maxWidth: .infinity)
        }
        .frame(height: 120)
    }
    private func colorBinding(_ storage: Binding<String>) -> Binding<Color> {
        Binding(
            get: { Color(speedHex: storage.wrappedValue) },
            set: { newColor in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(newColor).getRed(&r, green: &g, blue: &b, alpha: &a)
                storage.wrappedValue = String(format: "#%02X%02X%02X",
                    Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
            })
    }

    // MARK: 通用卡片样式（Net App 深色卡片风）
    private func card<Content: View>(_ title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(.cyan)
                Text(title).font(.headline)
                Spacer()
            }
            content()
        }
        .padding(16)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
    private func kv(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).monospacedDigit().multilineTextAlignment(.trailing)
        }.font(.subheadline)
    }
    private func bytesText(_ b: Double?) -> String {
        guard let b else { return "--" }
        return FormatSpeed.bytes(b)
    }
    private func pctText(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.0f%%", v)
    }
    private func bar(_ fraction: Double, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule().fill(color)
                    .frame(width: geo.size.width * CGFloat(max(0, min(1, fraction))))
            }
        }.frame(height: 8)
    }

    // MARK: 数据中心
    private var dataCenterPage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusCard
                    realtimeNetworkCard
                    realtimeMonitorCard
                    deviceCard
                    motionCard
                    cpuOverviewCard
                    memoryOverviewCard
                    batteryCard
                    screenCard
                    diskCard
                    networkStatusCard
                }.padding()
            }
            .background(Color.black)
            .navigationTitle("数据中心")
        }
    }

    private var statusCard: some View {
        card("状态", icon: "dot.radiowaves.left.and.right") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                statusItem("wifi", "Wi-Fi", net.networkName == "Wi-Fi" ? "已连接" : "未连接",
                           on: net.networkName == "Wi-Fi")
                statusItem("antenna.radiowaves.left.and.right", "蜂窝", net.networkName == "蜂窝数据" ? "使用中" : "待机",
                           on: net.networkName == "蜂窝数据")
                statusItem("bluetooth", "蓝牙", sys.bluetoothText, on: sys.bluetoothText == "已开启")
                statusItem("cpu", "芯片", sys.chipName, on: true)
                statusItem("calendar", "日期", dateText, on: true)
                statusItem("speaker.wave.2.fill", "音量",
                           sys.volume.map { String(format: "%.0f%%", $0 * 100) } ?? "--", on: true)
                statusItem("battery.75percent", "电量",
                           sys.batteryLevel.map { String(format: "%.0f%%", $0 * 100) } ?? "--", on: true)
                statusItem("internaldrive.fill", "磁盘",
                           sys.diskFree.map { "余 " + FormatSpeed.bytes($0) } ?? "--", on: true)
            }
        }
    }
    private var dateText: String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: sys.now)
    }
    private func statusItem(_ icon: String, _ name: String, _ value: String, on: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(on ? Color.cyan : Color.gray)
                .frame(width: 44, height: 44)
                .background((on ? Color.cyan : Color.gray).opacity(0.15))
                .clipShape(Circle())
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var realtimeNetworkCard: some View {
        card("实时网络", icon: "chart.bar.fill") {
            if net.isLiveContainer {
                Text("LC 版：默认只开悬浮窗（不抢音频），封面岛手动开。")
                    .font(.caption).foregroundStyle(.yellow)
            }
            BarChart(down: net.historyDown, up: net.historyUp)
                .frame(height: 120)
            // 左上传右下载（全软件统一）；小于 1K/s 数字隐藏不显示 --
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("上传").font(.caption).foregroundStyle(.secondary)
                    Text(FormatSpeed.speedAlways(net.upRate, mbps: useMbps))
                        .font(.title3.bold()).foregroundStyle(.orange).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("下载").font(.caption).foregroundStyle(.secondary)
                    Text(FormatSpeed.speedAlways(net.downRate, mbps: useMbps))
                        .font(.title3.bold()).foregroundStyle(.cyan).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            kv("总使用量（今日）",
               FormatSpeed.bytes(net.today.wifiDown + net.today.wifiUp + net.today.cellDown + net.today.cellUp))
            kv("峰值", "上传 \(FormatSpeed.speedAlways(net.peakUp, mbps: useMbps))  下载 \(FormatSpeed.speedAlways(net.peakDown, mbps: useMbps))")
            Button {
                net.startAll()
            } label: {
                Label(net.isLiveContainer ? (net.allOn ? "悬浮窗已开启" : "一键开启悬浮窗") : (net.allOn ? "真装版灵动岛已开启" : "一键开启真装版灵动岛"),
                      systemImage: "capsule.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
            HStack(spacing: 12) {
                Button {
                    net.toggleIsland()
                } label: {
                    Label(net.islandOn ? "关闭封面岛" : "封面岛（手动开）", systemImage: "capsule.fill")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
                Button {
                    net.togglePiP()
                } label: {
                    Label(net.pipOn ? "关闭悬浮窗" : "在悬浮窗显示", systemImage: "pip.fill")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            if !net.isLiveContainer {
                Text("默认只开真装版灵动岛，不抢正在播放；正在播放岛和悬浮窗可选，手动开哪个下次就自动开哪个。灵动岛网速在最右边如 850K/s、1M/s，无箭头，小于 1K/s 直接隐藏。真装版入口在设置里。")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(net.liveActivityDiag).font(.caption2).foregroundStyle(.secondary)
                if let err = net.liveActivityError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
            Text(net.counterDiag).font(.caption2).foregroundStyle(.secondary)
            if net.isLiveContainer {
                Text("封面岛占正在播放、会暂停抖音等其他软件，且跟听歌互相顶替，所以默认不开、手动开。悬浮窗混音不抢音频，默认开。")
                    .font(.caption2).foregroundStyle(.secondary)
                if !net.islandDiag.isEmpty {
                    Text(net.islandDiag).font(.caption2).foregroundStyle(.secondary)
                }
                if !net.pipDiag.isEmpty {
                    Text(net.pipDiag).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let err = net.island.errorMessage {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            if let err = net.pip.errorMessage {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            Divider()
            row("Wi-Fi", net.wifiDownRate, net.wifiUpRate)
            row("蜂窝数据", net.cellDownRate, net.cellUpRate)
            if showVPN {
                row("VPN/代理隧道", net.vpnDownRate, net.vpnUpRate)
                Text("总网速和峰值只算 Wi-Fi+蜂窝物理网卡，隧道单独显示不进总数，避免重复计数；峰值按至少 1 秒平均。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    private func row(_ name: String, _ d: Double, _ u: Double) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(FormatSpeed.speedAlways(u, mbps: useMbps)).foregroundStyle(.orange).monospacedDigit()
            Text(FormatSpeed.speedAlways(d, mbps: useMbps)).foregroundStyle(.cyan).monospacedDigit()
        }.font(.subheadline)
    }

    private var realtimeMonitorCard: some View {
        card("实时数据监控", icon: "waveform.path.ecg") {
            if sys.cpuCores.isEmpty {
                kv("CPU", "--")
            } else {
                ForEach(Array(sys.cpuCores.enumerated()), id: \.offset) { i, v in
                    HStack(spacing: 10) {
                        Text("核心 \(i + 1)").font(.caption).foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)
                        bar(v / 100, color: v > 80 ? .red : (v > 50 ? .orange : .green))
                        Text(String(format: "%.0f%%", v)).font(.caption).monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
            Divider()
            memRow("活跃", sys.memActive, .green)
            memRow("不活跃", sys.memInactive, .yellow)
            memRow("联动", sys.memWired, .purple)
            memRow("压缩", sys.memCompressed, .orange)
            memRow("空闲", sys.memFree, .gray)
            Divider()
            kv("磁盘读取", "--")
            kv("磁盘写入", "--")
            Text("磁盘读写系统不开放读取，显示 --。")
                .font(.caption2).foregroundStyle(.secondary)
            kv("系统状态", sys.thermalText)
            kv("FPS（本软件界面）", String(format: "%.0f", fpsMon.fps))
        }
    }
    private func memRow(_ name: String, _ b: Double?, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.caption).foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            bar((b ?? 0) / max(1, sys.physicalMemory), color: color)
            Text(bytesText(b)).font(.caption).monospacedDigit()
                .frame(width: 76, alignment: .trailing)
        }
    }

    private var deviceCard: some View {
        card("设备", icon: "iphone") {
            kv("机型", sys.deviceModelName)
            kv("芯片", sys.chipName)
            kv("系统", "iOS \(sys.iosVersion)")
            kv("运行时间", uptimeText)
            kv("内核", sys.kernelRelease)
            kv("主机名", sys.hostName)
        }
    }
    private var uptimeText: String {
        let s = Int(sys.uptime)
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时 \(m) 分" }
        return "\(h) 小时 \(m) 分"
    }

    private var motionCard: some View {
        card("运动传感器", icon: "gyroscope") {
            Text("加速度计").font(.subheadline).foregroundStyle(.secondary)
            LineChart(down: sys.accelHistory, up: [], fixedMax: 2.5)
                .frame(height: 70)
            Text(sys.accelText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Text("陀螺仪").font(.subheadline).foregroundStyle(.secondary)
            LineChart(down: sys.gyroHistory, up: [], fixedMax: 3)
                .frame(height: 70)
            Text(sys.gyroText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var cpuOverviewCard: some View {
        card("CPU 概览", icon: "cpu") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("总占用").font(.caption).foregroundStyle(.secondary)
                    Text(pctText(sys.cpuTotal)).font(.title.bold()).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("核心数").font(.caption).foregroundStyle(.secondary)
                    Text(sys.cpuCores.isEmpty ? "--" : "\(sys.cpuCores.count)")
                        .font(.title3.bold()).monospacedDigit()
                }
            }
            bar((sys.cpuTotal ?? 0) / 100, color: .green)
            kv("芯片", sys.chipName)
            kv("发热状态", sys.thermalText)
        }
    }

    private var memoryOverviewCard: some View {
        card("内存概览", icon: "memorychip") {
            let used = (sys.memActive ?? 0) + (sys.memWired ?? 0) + (sys.memCompressed ?? 0)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已用（活跃+联动+压缩）").font(.caption).foregroundStyle(.secondary)
                    Text(sys.memActive == nil ? "--" : FormatSpeed.bytes(used))
                        .font(.title3.bold()).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("总内存").font(.caption).foregroundStyle(.secondary)
                    Text(FormatSpeed.bytes(sys.physicalMemory)).font(.title3.bold()).monospacedDigit()
                }
            }
            bar(used / max(1, sys.physicalMemory), color: .cyan)
            kv("空闲", bytesText(sys.memFree))
            kv("不活跃", bytesText(sys.memInactive))
        }
    }

    private var batteryCard: some View {
        card("电池状态", icon: "battery.75percent") {
            HStack {
                Text(sys.batteryLevel.map { String(format: "%.0f%%", $0 * 100) } ?? "--")
                    .font(.title.bold()).monospacedDigit()
                Spacer()
                Text(sys.batteryStateText).foregroundStyle(.secondary)
            }
            bar(sys.batteryLevel ?? 0, color: (sys.batteryLevel ?? 1) < 0.2 ? .red : .green)
            Text("电池健康度、循环次数系统不开放给普通软件，显示 --。")
                .font(.caption2).foregroundStyle(.secondary)
            kv("健康度", "--")
            kv("循环次数", "--")
        }
    }

    private var screenCard: some View {
        card("屏幕与显示", icon: "rectangle.inset.filled") {
            let screen = UIScreen.main
            let pxW = Int(screen.bounds.width * screen.scale)
            let pxH = Int(screen.bounds.height * screen.scale)
            kv("分辨率", "\(pxW) × \(pxH) px")
            kv("逻辑尺寸", "\(Int(screen.bounds.width)) × \(Int(screen.bounds.height)) pt @\(Int(screen.scale))x")
            kv("刷新率上限", "\(screen.maximumFramesPerSecond) Hz")
            kv("当前 FPS（本软件）", String(format: "%.0f", fpsMon.fps))
            kv("亮度", String(format: "%.0f%%", screen.brightness * 100))
        }
    }

    private var diskCard: some View {
        card("磁盘空间", icon: "internaldrive.fill") {
            HStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.10), lineWidth: 14)
                    Circle()
                        .trim(from: 0, to: diskUsedFraction)
                        .stroke(Color.cyan, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(String(format: "%.0f%%", diskUsedFraction * 100))
                            .font(.headline).monospacedDigit()
                        Text("已用").font(.caption2).foregroundStyle(.secondary)
                    }
                }.frame(width: 104, height: 104)
                VStack(alignment: .leading, spacing: 8) {
                    kv("总容量", bytesText(sys.diskTotal))
                    kv("已用", diskUsedText)
                    kv("可用", bytesText(sys.diskFree))
                }
            }
        }
    }
    private var diskUsedFraction: CGFloat {
        guard let t = sys.diskTotal, let f = sys.diskFree, t > 0 else { return 0 }
        return CGFloat(max(0, min(1, (t - f) / t)))
    }
    private var diskUsedText: String {
        guard let t = sys.diskTotal, let f = sys.diskFree else { return "--" }
        return FormatSpeed.bytes(max(0, t - f))
    }

    private var networkStatusCard: some View {
        card("网络状态", icon: "network") {
            kv("当前网络", net.networkName)
            kv("本地 IP", sys.localIP)
            HStack {
                Text("公网 IP").foregroundStyle(.secondary)
                Spacer()
                Text(sys.publicIP).monospacedDigit()
                Button {
                    sys.publicIP = "--"
                    sys.fetchPublicIP()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }.font(.subheadline)
            kv("上传", FormatSpeed.speedAlways(net.upRate, mbps: useMbps))
            kv("下载", FormatSpeed.speedAlways(net.downRate, mbps: useMbps))
        }
    }

    // MARK: 网速测试
    @State private var testRunning = false
    @State private var testDownText = ""
    @State private var testUpText = ""
    @State private var testNote = "点开始测速，下载约 25MB、上传约 5MB，注意流量。"
    private var speedTestPage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    card("网速测试", icon: "speedometer") {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("上传").font(.caption).foregroundStyle(.secondary)
                                Text(testUpText).font(.title2.bold()).foregroundStyle(.orange)
                                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("下载").font(.caption).foregroundStyle(.secondary)
                                Text(testDownText).font(.title2.bold()).foregroundStyle(.cyan)
                                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                        Button {
                            runSpeedTest()
                        } label: {
                            Label(testRunning ? "测速中…" : "开始测速", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(testRunning)
                        Text(testNote).font(.caption).foregroundStyle(.secondary)
                    }
                    card("实时网速", icon: "chart.bar.fill") {
                        BarChart(down: net.historyDown, up: net.historyUp).frame(height: 110)
                        kv("上传", FormatSpeed.speedAlways(net.upRate, mbps: useMbps))
                        kv("下载", FormatSpeed.speedAlways(net.downRate, mbps: useMbps))
                        kv("当前网络", net.networkName)
                    }
                }.padding()
            }
            .background(Color.black)
            .navigationTitle("网速测试")
        }
    }
    private func runSpeedTest() {
        testRunning = true
        testDownText = "测中…"
        testUpText = ""
        testNote = "正在测下载…"
        Task {
            let (down, downNote) = await Self.measureDownload()
            await MainActor.run {
                testDownText = down.map { FormatSpeed.speedAlways($0, mbps: useMbps) } ?? "失败"
                testNote = down == nil ? "下载测速失败：\(downNote)" : "下载源 \(downNote)，正在测上传…"
                testUpText = "测中…"
            }
            let (up, upNote) = await Self.measureUpload()
            await MainActor.run {
                testUpText = up.map { FormatSpeed.speedAlways($0, mbps: useMbps) } ?? "失败"
                testNote = up == nil
                    ? "上传测速失败：\(upNote)（下载结果可用）"
                    : "测速完成，下载源 \(downNote)，上传源 \(upNote)。"
                testRunning = false
            }
        }
    }
    /// 多源兜底：一个源连不上自动换下一个，失败把每个源的原因都报出来
    private static func measureDownload() async -> (Double?, String) {
        let sources: [(String, String, Bool)] = [
            ("Cloudflare", "https://speed.cloudflare.com/__down?bytes=25000000", false),
            ("CacheFly", "https://cachefly.cachefly.net/100mb.test", true),
            ("OVH", "https://proof.ovh.net/files/100Mb.dat", true),
            ("阿里云镜像", "https://mirrors.aliyun.com/ubuntu-releases/24.04/ubuntu-24.04.3-desktop-amd64.iso", true),
        ]
        var errors: [String] = []
        for (name, urlString, useRange) in sources {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            req.cachePolicy = .reloadIgnoringLocalCacheData
            if useRange { req.setValue("bytes=0-26214399", forHTTPHeaderField: "Range") }
            let start = Date()
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let dt = Date().timeIntervalSince(start)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 || code == 206 else {
                    errors.append("\(name) HTTP \(code)"); continue
                }
                guard dt > 0.2, data.count > 100_000 else {
                    errors.append("\(name) 数据太少(\(data.count)字节)"); continue
                }
                return (Double(data.count) / dt, name)
            } catch {
                errors.append("\(name) \(error.localizedDescription)")
            }
        }
        return (nil, errors.joined(separator: "；"))
    }
    private static func measureUpload() async -> (Double?, String) {
        let sources: [(String, String, Int)] = [
            ("Cloudflare", "https://speed.cloudflare.com/__up", 5 * 1024 * 1024),
            ("Cloudflare小包", "https://speed.cloudflare.com/__up", 1 * 1024 * 1024),
            ("Postman Echo", "https://postman-echo.com/post", 2 * 1024 * 1024),
        ]
        var errors: [String] = []
        for (name, urlString, size) in sources {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let body = Data(repeating: 0x61, count: size)
            let start = Date()
            do {
                let (_, resp) = try await URLSession.shared.upload(for: req, from: body)
                let dt = Date().timeIntervalSince(start)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code) else {
                    errors.append("\(name) HTTP \(code)"); continue
                }
                guard dt > 0.2 else {
                    errors.append("\(name) 太快测不准"); continue
                }
                return (Double(body.count) / dt, name)
            } catch {
                errors.append("\(name) \(error.localizedDescription)")
            }
        }
        return (nil, errors.joined(separator: "；"))
    }

    // MARK: Wi-Fi 信号
    private var wifiPage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    card("Wi-Fi 信号", icon: "wifi") {
                        kv("当前网络", net.networkName)
                        kv("Wi-Fi 名称（SSID）", "--")
                        kv("信号强度", "--")
                        kv("本地 IP", sys.localIP)
                        kv("公网 IP", sys.publicIP)
                        Text("iOS 不开放 Wi-Fi 名称和信号强度给普通软件（要特殊权限），这里显示 --，不造假。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    card("实时网速", icon: "chart.bar.fill") {
                        BarChart(down: net.historyDown, up: net.historyUp).frame(height: 110)
                        row("Wi-Fi", net.wifiDownRate, net.wifiUpRate)
                        row("蜂窝数据", net.cellDownRate, net.cellUpRate)
                        if showVPN {
                            row("VPN/代理隧道", net.vpnDownRate, net.vpnUpRate)
                        }
                    }
                }.padding()
            }
            .background(Color.black)
            .navigationTitle("Wi-Fi信号")
        }
    }

    // MARK: 流量统计
    private var statsPage: some View {
        NavigationStack {
            List {
                Section("今日流量") {
                    statRow("Wi-Fi 上传", net.today.wifiUp)
                    statRow("Wi-Fi 下载", net.today.wifiDown)
                    statRow("蜂窝上传", net.today.cellUp)
                    statRow("蜂窝下载", net.today.cellDown)
                    statRow("今日合计", net.today.wifiDown + net.today.wifiUp + net.today.cellDown + net.today.cellUp)
                    Button("清零今日统计", role: .destructive) { net.resetToday() }
                }
                Section("本次运行") {
                    statRow("上传", net.sessionUp)
                    statRow("下载", net.sessionDown)
                    Text("峰值 上传 \(FormatSpeed.speedAlways(net.peakUp, mbps: useMbps))  下载 \(FormatSpeed.speedAlways(net.peakDown, mbps: useMbps))")
                }
                Section {
                    Text("今日统计按网卡计数累计，软件关闭期间的流量会在下次打开时补上（手机重启后计数清零，那段补不回来）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("流量统计")
        }
    }
    private func statRow(_ t: String, _ b: Double) -> some View {
        HStack { Text(t); Spacer(); Text(FormatSpeed.bytes(b)).monospacedDigit() }
    }

    // MARK: 设置页（原有设置全保留，版本号在底部）
    private var settingsPage: some View {
        NavigationStack {
            List {
                Section("显示") {
                    Picker("刷新间隔", selection: $interval) {
                        Text("0.5 秒").tag(0.5)
                        Text("1 秒").tag(1.0)
                        Text("2 秒").tag(2.0)
                    }
                    Toggle("用 Mbps 显示", isOn: $useMbps)
                    Toggle("显示 VPN/代理隧道", isOn: $showVPN)
                }
                Section("灵动岛") {
                    Toggle("灵动岛挂后台（正在播放，可选）", isOn: Binding(
                        get: { net.islandOn },
                        set: { _ in net.toggleIsland() }))
                    Text("借正在播放占灵动岛：封面大字显示网速，约 2.5 秒更新一次。注意：它必须非混音才上得了岛，开着会暂停抖音等其他软件、跟听歌互相顶替，没有办法两全；LC 版默认不开，要用手动开。悬浮窗混音不抢音频。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.island.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                    if !net.islandDiag.isEmpty {
                        Text(net.islandDiag).font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("显示模式", selection: $displayModeRaw) {
                        Text("上传+下载").tag(SpeedDisplayMode.both.rawValue)
                        Text("只看上传").tag(SpeedDisplayMode.upOnly.rawValue)
                        Text("只看下载").tag(SpeedDisplayMode.downOnly.rawValue)
                    }.pickerStyle(.segmented)
                    Text("横屏时灵动岛数字自动隐藏（靠重力感应判断手机方向），转回竖屏恢复。")
                        .font(.caption).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("数字大小"); Spacer(); Text("\(Int(islandFontScale * 100))%").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $islandFontScale, in: 0.6...1.4, step: 0.05)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("数字透明度"); Spacer(); Text("\(Int(islandOpacity * 100))%").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $islandOpacity, in: 0.3...1.0, step: 0.05)
                    }
                    ColorPicker("上传颜色", selection: colorBinding($upColorHex), supportsOpacity: false)
                    ColorPicker("下载颜色", selection: colorBinding($downColorHex), supportsOpacity: false)
                    Text("灵动岛只显示数字，不显示上下箭头；左边上传、右边下载，颜色可分别改，两版都生效。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !net.isLiveContainer {
                        Button(net.liveActivityOn ? "关闭真装版灵动岛" : "开启真装版灵动岛（Live Activity）") {
                            net.toggleLiveActivity()
                        }
                        Text("默认只开真装版灵动岛，不抢正在播放；上面的正在播放岛可选。打开软件自动开启，手动关掉的下次不自动开。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let err = net.liveActivityError {
                            Text(err).font(.caption).foregroundStyle(.red)
                        }
                    }
                    Toggle("允许其他软件同时播放", isOn: $mixWithOthers)
                    Text("默认开：悬浮窗无声音频混音，不暂停抖音等其他软件。封面岛例外——它必须非混音才上得了岛，开着就会暂停其他软件，这个开关管不了它。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("画中画悬浮窗", isOn: Binding(
                        get: { net.pipOn },
                        set: { _ in net.togglePiP() }))
                    pipPreview
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("悬浮窗长度（宽度）"); Spacer(); Text("\(Int(pipWidthPercent * 100))% 屏幕宽").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $pipWidthPercent, in: 0.25...0.80, step: 0.01)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("悬浮窗高度比例"); Spacer(); Text("\(Int(pipHeightRatio * 100))% 宽").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $pipHeightRatio, in: 0.15...0.60, step: 0.01)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("悬浮窗数字大小"); Spacer(); Text("\(Int(pipFontScale * 100))%").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $pipFontScale, in: 0.5...1.6, step: 0.05)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("悬浮窗背景透明度"); Spacer(); Text("\(Int(pipBackgroundOpacity * 100))%").foregroundStyle(.secondary).monospacedDigit() }
                        Slider(value: $pipBackgroundOpacity, in: 0.0...1.0, step: 0.05)
                    }
                    Text("上面是实时预览，拖滑杆就变。宽度/高度改完停手会自动重启悬浮窗按新尺寸开（没开就下次开生效；系统画中画有最小高度，长度调短时高度会自动补到最小值，不然会被系统拉成整屏宽，预览已按实际样子画）；数字大小/背景透明度下一段就生效（背景透明度 100% 背景最实、0% 背景最淡，只管悬浮窗背景，跟上面的数字透明度分开；系统画中画视频本身不透，调低是背景变淡接近黑，不能透出底下软件）。悬浮窗出来后还能双指捏合缩放、拖动位置；占用画中画，跟视频画中画冲突。数字透明度/颜色/显示模式/横屏隐藏跟灵动岛共用上面的设置。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.pip.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                    if !net.pipDiag.isEmpty {
                        Text(net.pipDiag).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    HStack {
                        Image(systemName: "info.circle")
                        Text("网速 \(AppVersion.display)")
                        Spacer()
                        Text("当前版本").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
        }
    }
}

/// 实时网络柱状图：下载青色柱、上传橙色柱
struct BarChart: View {
    var down: [Double]
    var up: [Double]
    var body: some View {
        Canvas { ctx, size in
            for i in 0...3 {
                let y = size.height * CGFloat(i) / 3
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(.white.opacity(0.10)), lineWidth: 1)
            }
            let n = max(down.count, up.count)
            guard n > 0 else { return }
            let maxV = max(1, (down + up).max() ?? 1)
            let slot = size.width / CGFloat(max(60, n))
            let barW = max(1.5, slot * 0.36)
            for i in 0..<n {
                let x = CGFloat(i) * slot
                if i < down.count {
                    let h = max(1.5, size.height * CGFloat(min(1, down[i] / maxV)) * 0.94)
                    let rect = CGRect(x: x, y: size.height - h, width: barW, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.cyan))
                }
                if i < up.count {
                    let h = max(1.5, size.height * CGFloat(min(1, up[i] / maxV)) * 0.94)
                    let rect = CGRect(x: x + barW + 1, y: size.height - h, width: barW, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.orange))
                }
            }
        }
    }
}

struct LineChart: View {
    var down: [Double]
    var up: [Double]
    var fixedMax: Double? = nil
    var body: some View {
        Canvas { ctx, size in
            let maxV = fixedMax ?? max(1, (down + up).max() ?? 1)
            for i in 0...3 {
                let y = size.height * CGFloat(i) / 3
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(.white.opacity(0.12)), lineWidth: 1)
            }
            drawLine(ctx, size, down, maxV, .cyan)
            if !up.isEmpty { drawLine(ctx, size, up, maxV, .orange) }
        }
    }
    private func drawLine(_ ctx: GraphicsContext, _ size: CGSize,
                          _ values: [Double], _ maxV: Double, _ color: Color) {
        guard values.count > 1 else { return }
        var p = Path()
        for (i, v) in values.enumerated() {
            let x = size.width * CGFloat(i) / CGFloat(max(59, values.count - 1))
            let y = size.height - size.height * CGFloat(min(1, v / maxV)) * 0.92 - 2
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }
}
