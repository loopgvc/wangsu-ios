
import SwiftUI
import UIKit

enum AppVersion {
    // 规则同幻音坊：每次改代码推送，同步更新版本号（北京时间 年月日-时分），显示在设置底部
    static let display = "v1.0.20261221-0011"
}

struct ContentView: View {
    @StateObject private var net = NetworkMonitor()
    @StateObject private var fpsMon = FPSMonitor()
    @AppStorage("wangsu.mbps") private var useMbps = false
    @AppStorage("wangsu.showVPN") private var showVPN = true
    @AppStorage("wangsu.interval") private var interval = 1.0
    @AppStorage("wangsu.islandFontScale") private var islandFontScale = 1.0
    @AppStorage("wangsu.islandOpacity") private var islandOpacity = 1.0
    @AppStorage("wangsu.displayMode") private var displayModeRaw = SpeedDisplayMode.both.rawValue
    @AppStorage("wangsu.upColorHex") private var upColorHex = SpeedColor.defaultUpHex
    @AppStorage("wangsu.downColorHex") private var downColorHex = SpeedColor.defaultDownHex

    var body: some View {
        TabView {
            speedPage.tabItem { Label("网速", systemImage: "speedometer") }
            fpsPage.tabItem { Label("FPS", systemImage: "waveform.path.ecg") }
            statsPage.tabItem { Label("统计", systemImage: "chart.bar.fill") }
            settingsPage.tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            fpsMon.start()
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
            net.pip.fontScale = islandFontScale
            net.pip.opacity = islandOpacity
            net.pip.displayMode = mode
            net.pip.upColorHex = upColorHex
            net.pip.downColorHex = downColorHex
            net.liveUpColorHex = upColorHex
            net.liveDownColorHex = downColorHex
        }
        .onChange(of: fpsMon.fps) { _, v in net.setFPS(v) }
        .onChange(of: interval) { _, v in net.refreshInterval = v }
        .onChange(of: useMbps) { _, v in net.islandMbps = v }
        .onChange(of: islandFontScale) { _, v in net.island.fontScale = v; net.island.refreshArtwork(); net.liveFontScale = v; net.refreshLiveActivity(); net.pip.fontScale = v; net.pip.refresh() }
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

    // MARK: 网速页
    private var speedPage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        Image(systemName: net.networkName == "Wi-Fi" ? "wifi" : "antenna.radiowaves.left.and.right")
                        Text("当前网络：\(net.networkName)").font(.headline)
                        Spacer()
                        Text(String(format: "%.0f FPS", fpsMon.fps)).foregroundStyle(.secondary)
                    }
                    bigCard(title: "下载", value: FormatSpeed.speed(net.downRate, mbps: useMbps), color: .cyan)
                    bigCard(title: "上传", value: FormatSpeed.speed(net.upRate, mbps: useMbps), color: .orange)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("历史曲线（最近约 2 分钟）").font(.subheadline).foregroundStyle(.secondary)
                        LineChart(down: net.historyDown, up: net.historyUp)
                            .frame(height: 160)
                        HStack {
                            Label("下载", systemImage: "circle.fill").foregroundStyle(.cyan)
                            Label("上传", systemImage: "circle.fill").foregroundStyle(.orange)
                            Spacer()
                            Text("峰值 下载 \(FormatSpeed.speed(net.peakDown, mbps: useMbps)) 上传 \(FormatSpeed.speed(net.peakUp, mbps: useMbps))")
                                .font(.caption).foregroundStyle(.secondary)
                        }.font(.caption)
                    }
                    .padding().background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 16))
                    detailCard
                    Button {
                        net.toggleIsland()
                    } label: {
                        Label(net.islandOn ? "关闭灵动岛挂后台" : "开启灵动岛挂后台",
                              systemImage: "capsule.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("借正在播放占灵动岛：后台循环无声音频保活，歌名位置每秒显示网速数字，切到别的 App 也能看，LiveContainer 里也能挂。会占用正在播放，跟幻音坊等听歌软件冲突，谁后播谁占岛；听歌时先关掉这个。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.island.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                    Button {
                        net.toggleLiveActivity()
                    } label: {
                        Label(net.liveActivityOn ? "关闭真装版灵动岛" : "开启真装版灵动岛（Live Activity）",
                              systemImage: "capsule").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Text("真装版灵动岛/锁屏小组件需要真装（SideStore 签名安装）才能用，LiveContainer 里用不了；上面的挂后台版 LC 里就能用。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        net.togglePiP()
                    } label: {
                        Label(net.pipOn ? "关闭画中画悬浮窗" : "开启画中画悬浮窗",
                              systemImage: "pip.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Text("画中画小窗显示网速数字，可拖动、可缩放，切到别的 App 也能看。占用画中画，跟视频类 App 的画中画冲突，同时只能开一个；看视频画中画时先关掉这个。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.pip.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }.padding()
            }
            .navigationTitle("实时网速")
        }
    }

    private func bigCard(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(size: 44, weight: .bold, design: .rounded))
                .foregroundStyle(color).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var detailCard: some View {
        VStack(spacing: 10) {
            row("Wi-Fi", net.wifiDownRate, net.wifiUpRate)
            Divider()
            row("蜂窝数据", net.cellDownRate, net.cellUpRate)
            if showVPN {
                Divider()
                row("VPN/代理隧道", net.vpnDownRate, net.vpnUpRate)
                Text("总网速只算 Wi-Fi+蜂窝，隧道单独显示，避免重复计数。")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding().background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 16))
    }
    private func row(_ name: String, _ d: Double, _ u: Double) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(FormatSpeed.speed(d, mbps: useMbps)).foregroundStyle(.cyan).monospacedDigit()
            Text(FormatSpeed.speed(u, mbps: useMbps)).foregroundStyle(.orange).monospacedDigit()
        }.font(.subheadline)
    }

    // MARK: FPS 页
    private var fpsPage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    bigCard(title: "当前 FPS（本软件界面）",
                            value: String(format: "%.0f", fpsMon.fps), color: .green)
                    HStack(spacing: 12) {
                        miniStat("帧时间", String(format: "%.1f ms", fpsMon.frameMs))
                        miniStat("平均", String(format: "%.0f", fpsMon.avgFPS))
                        miniStat("最低", String(format: "%.0f", fpsMon.minFPS))
                        miniStat("最高", String(format: "%.0f", fpsMon.maxFPS))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("FPS 曲线").font(.subheadline).foregroundStyle(.secondary)
                        LineChart(down: fpsMon.history, up: [], fixedMax: max(60, fpsMon.refreshCap))
                            .frame(height: 160)
                    }
                    .padding().background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 16))
                    Text("屏幕刷新率上限 \(Int(fpsMon.refreshCap))Hz。FPS 只测本软件自己的界面，iOS 不允许读别的 App/游戏帧率。")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding()
            }
            .navigationTitle("FPS")
        }
    }
    private func miniStat(_ t: String, _ v: String) -> some View {
        VStack(spacing: 4) {
            Text(t).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 统计页
    private var statsPage: some View {
        NavigationStack {
            List {
                Section("今日流量") {
                    statRow("Wi-Fi 下载", net.today.wifiDown)
                    statRow("Wi-Fi 上传", net.today.wifiUp)
                    statRow("蜂窝下载", net.today.cellDown)
                    statRow("蜂窝上传", net.today.cellUp)
                    statRow("今日合计", net.today.wifiDown + net.today.wifiUp + net.today.cellDown + net.today.cellUp)
                    Button("清零今日统计", role: .destructive) { net.resetToday() }
                }
                Section("本次运行") {
                    statRow("下载", net.sessionDown)
                    statRow("上传", net.sessionUp)
                    Text("峰值 下载 \(FormatSpeed.speed(net.peakDown, mbps: useMbps))  上传 \(FormatSpeed.speed(net.peakUp, mbps: useMbps))")
                }
                Section {
                    Text("今日统计按网卡计数累计，软件关闭期间的流量会在下次打开时补上（手机重启后计数清零，那段补不回来）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("统计")
        }
    }
    private func statRow(_ t: String, _ b: Double) -> some View {
        HStack { Text(t); Spacer(); Text(FormatSpeed.bytes(b)).monospacedDigit() }
    }

    // MARK: 设置页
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
                    Toggle("灵动岛挂后台（正在播放）", isOn: Binding(
                        get: { net.islandOn },
                        set: { _ in net.toggleIsland() }))
                    Text("借正在播放占灵动岛：后台循环无声音频保活，歌名位置每秒显示网速，切到别的 App 也能看，LiveContainer 里也能挂。会占用正在播放，跟幻音坊等听歌软件冲突，谁后播谁占岛；听歌时先关掉。后台时 FPS 是本软件界面的旧值，不显示。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.island.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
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
                    Button(net.liveActivityOn ? "关闭真装版灵动岛" : "开启真装版灵动岛（Live Activity）") {
                        net.toggleLiveActivity()
                    }
                    Text("真装版灵动岛和锁屏/桌面小组件要真装才能用；上面的挂后台版 LC 里就能用。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("画中画悬浮窗", isOn: Binding(
                        get: { net.pipOn },
                        set: { _ in net.togglePiP() }))
                    Text("画中画小窗显示网速，可拖动缩放，切别的 App 也能看；占用画中画，跟视频画中画冲突。数字大小/透明度/颜色/显示模式/横屏隐藏跟灵动岛共用上面的设置。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = net.pip.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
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

struct LineChart: View {
    var down: [Double]
    var up: [Double]
    var fixedMax: Double? = nil
    var body: some View {
        Canvas { ctx, size in
            let maxV = fixedMax ?? max(1, (down + up).max() ?? 1)
            // 网格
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
            let x = size.width * CGFloat(i) / CGFloat(max(119, values.count - 1))
            let y = size.height - size.height * CGFloat(min(1, v / maxV)) * 0.92 - 2
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }
}
