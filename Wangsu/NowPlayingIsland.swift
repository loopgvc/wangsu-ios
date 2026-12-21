import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine
import CoreMotion

/// 网速自己的无声音频只用来保活，默认必须跟抖音等其他软件混音，
/// 不能独占音频把别的软件暂停。设置关掉后才恢复独占。
enum WangsuAudioSession {
    static let mixWithOthersKey = "wangsu.mixWithOthers"
    static var savedMixWithOthers: Bool {
        UserDefaults.standard.object(forKey: mixWithOthersKey) as? Bool ?? true
    }
    /// 封面岛开着时必须非混音：系统只认非混音会话为「正在播放」，
    /// 带 .mixWithOthers 写了 NowPlaying 也不会上灵动岛（WWDC22 规则，
    /// 这正是封面岛一直没数字的根源）。悬浮窗单独开时才混音不抢抖音。
    static var nowPlayingActive = false
    static func configure(mixWithOthers: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        let effectiveMix = mixWithOthers && !nowPlayingActive
        let options: AVAudioSession.CategoryOptions = effectiveMix ? [.mixWithOthers] : []
        try session.setCategory(.playback, mode: .default, options: options)
        try session.setActive(true)
    }
    static func activate(mixWithOthers: Bool) {
        try? configure(mixWithOthers: mixWithOthers)
    }
}

/// 横屏判断：本软件只支持竖屏，后台时场景方向永远是竖屏，
/// 所以不能靠 interfaceOrientation。改用设备方向通知 + 重力感应：
/// 别的软件横屏时手机物理上是横着的，重力 x 分量大。
@MainActor
final class DeviceOrientationMonitor {
    static let shared = DeviceOrientationMonitor()
    private let motion = CMMotionManager()
    private var started = false
    private var observer: NSObjectProtocol?
    private(set) var isLandscape = false

    func start() {
        guard !started else { return }
        started = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observer = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in _ = self?.refresh() }
        }
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.25
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                guard let g = data?.gravity else { return }
                Task { @MainActor in self?.update(x: g.x, y: g.y) }
            }
        } else if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.25
            motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let a = data?.acceleration else { return }
                Task { @MainActor in self?.update(x: a.x, y: a.y) }
            }
        }
        _ = refresh()
    }

    @discardableResult
    private func update(x: Double, y: Double) -> Bool {
        // 平放时 x/y 都小，保持上次判断，不乱跳；返回是否已明确判断
        if abs(x) > 0.55, abs(x) > abs(y) + 0.1 {
            isLandscape = true
            return true
        } else if abs(y) > 0.55, abs(y) > abs(x) + 0.1 {
            isLandscape = false
            return true
        }
        return false
    }

    @discardableResult
    func refresh() -> Bool {
        if !started { start() }
        // 重力优先：后台时 UIDevice 方向可能是旧值（竖屏），
        // 若先看它会把横屏判断覆盖掉，这正是之前没生效的坑
        if let g = motion.deviceMotion?.gravity, update(x: g.x, y: g.y) {
            return isLandscape
        }
        if let a = motion.accelerometerData?.acceleration, update(x: a.x, y: a.y) {
            return isLandscape
        }
        let o = UIDevice.current.orientation
        if o.isLandscape {
            isLandscape = true
        } else if o.isPortrait {
            isLandscape = false
        }
        return isLandscape
    }
}

/// 借「正在播放」占灵动岛挂后台：
/// 后台循环播放无声音频保活，把网速写进歌名，每秒更新 Now Playing 信息。
/// LiveContainer 里也能用（不依赖系统扩展）；代价是占用正在播放，
/// 跟幻音坊等听歌软件冲突——谁后播谁占岛。
@MainActor
final class NowPlayingIsland: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var errorMessage: String?
    /// 界面诊断行：封面岛没出现时截图看写入到哪一步
    @Published private(set) var diagMessage: String?

    /// 由 NetworkMonitor 提供最新数值，岛内 1 秒定时器拉取
    /// 数字大小倍率 / 透明度，设置页滑杆调整并持久化
    var fontScale: Double = 1.0
    var opacity: Double = 1.0
    /// 显示模式：上传+下载/只看上传/只看下载
    var displayMode: SpeedDisplayMode = .both
    /// 上传/下载数字颜色（十六进制，设置里可改）
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
    var mixWithOthers: Bool = WangsuAudioSession.savedMixWithOthers
    var valueProvider: (@MainActor () -> (down: Double, up: Double, fps: Double, network: String, mbps: Bool))?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var timer: Timer?
    private var startDate: Date?
    private var commandsRegistered = false
    private var interruptionObserver: NSObjectProtocol?
    // 封面缓存：每换一次封面系统就播一次翻转动画，所以数值变化不大时
    // 复用旧封面对象不重画，只在档位明显变化时才换
    private var cachedArtwork: MPMediaItemArtwork?
    private var cachedArtworkDown: Double = -1
    private var cachedArtworkUp: Double = -1
    private var cachedArtworkDownText = ""
    private var cachedArtworkUpText = ""
    private var cachedArtworkMbps = false
    private var cachedArtworkHidden = false
    private var cachedArtworkScale: Double = -1
    private var cachedArtworkOpacity: Double = -1
    private var cachedArtworkMode: SpeedDisplayMode?
    private var cachedArtworkUpColor = ""
    private var cachedArtworkDownColor = ""
    private var lastTitle = ""
    private var lastNetwork = "\u{0}"
    private var lastSubmitAt = Date.distantPast

    func start() {
        guard !isOn else { return }
        WangsuAudioSession.nowPlayingActive = true
        do {
            // .playback 且非混音才能成为正在播放上灵动岛；
            // 代价是开启瞬间可能暂停抖音一次，抖音再播会反过来占岛
            try WangsuAudioSession.configure(mixWithOthers: mixWithOthers)
            try startSilentLoop()
        } catch {
            WangsuAudioSession.nowPlayingActive = false
            errorMessage = "开启失败：\(error.localizedDescription)"
            isOn = false
            return
        }
        errorMessage = nil
        isOn = true
        DeviceOrientationMonitor.shared.start()
        cachedArtwork = nil
        lastTitle = ""
        lastNetwork = "\u{0}"
        lastSubmitAt = .distantPast
        startDate = Date()
        registerRemoteCommands()
        observeInterruptions()
        updateNowPlaying()
        startTimer()
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        WangsuAudioSession.nowPlayingActive = false
        timer?.invalidate(); timer = nil
        player.stop()
        engine.stop()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        // 不主动停用会话：悬浮窗可能还在用同一会话保活，停用会把悬浮窗一起打断
        if let o = interruptionObserver {
            NotificationCenter.default.removeObserver(o)
            interruptionObserver = nil
        }
    }

    // MARK: 无声音频循环
    private func startSilentLoop() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else {
            throw NSError(domain: "wangsu.island", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "音频格式创建失败"])
        }
        let frames: AVAudioFrameCount = 44100 // 1 秒静音，循环播放
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw NSError(domain: "wangsu.island", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "音频缓冲创建失败"])
        }
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for ch in 0..<Int(format.channelCount) {
                memset(channels[ch], 0, Int(frames) * MemoryLayout<Float>.stride)
            }
        }
        if player.engine == nil {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        engine.mainMixerNode.outputVolume = 0
        if !engine.isRunning { try engine.start() }
        player.stop()
        player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        player.play()
    }

    // MARK: 每 2.5 秒更新歌名里的网速（太频繁会让封面一直翻转）
    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func compact(_ bytesPerSec: Double, mbps: Bool) -> String {
        // 小于 1KB/s 直接隐藏，不显示 --
        if bytesPerSec < 1024 { return "" }
        return FormatSpeed.speed(bytesPerSec, mbps: mbps).replacingOccurrences(of: " ", with: "")
    }

    /// 当前是否横屏：靠重力感应判断手机物理方向（本软件竖屏锁定，
    /// 场景方向在别的软件横屏时也不会变，之前就是因此没生效）
    var isLandscapeNow: Bool {
        DeviceOrientationMonitor.shared.refresh()
    }

    func updateNowPlaying(force: Bool = false) {
        guard isOn else { return }
        // 主循环每秒也会调进来：封面岛最快 2.5 秒提交一次，
        // 不然每秒换封面/标题，灵动岛一直翻转（用户反馈翻转太快）
        if !force, Date().timeIntervalSince(lastSubmitAt) < 2.5 { return }
        if !player.isPlaying || !engine.isRunning { resume() }
        let v = valueProvider?() ?? (down: 0, up: 0, fps: 0, network: "", mbps: false)
        let hidden = isLandscapeNow
        var titleParts: [String] = []
        // 不显示上下箭头标签，只留数字（左上传右下载，靠位置和颜色区分）
        if displayMode.showUp { let t = compact(v.up, mbps: v.mbps); if !t.isEmpty { titleParts.append(t) } }
        if displayMode.showDown { let t = compact(v.down, mbps: v.mbps); if !t.isEmpty { titleParts.append(t) } }
        var title = hidden ? "" : titleParts.joined(separator: " ")
        // 两侧都小于 1K 时标题为空，系统会把正在播放整个藏掉，
        // 封面岛看起来就是没出现。留一个小圆点占位（不显示数字，
        // 不违反小于 1K 隐藏），岛先占住，有流量立刻换数字。
        if title.isEmpty && !hidden { title = "•" }
        // 后台时本软件界面不刷新，FPS 是旧值，不显示免得误导
        if !hidden, UIApplication.shared.applicationState == .active, v.fps > 0 {
            title += " FPS\(Int(v.fps.rounded()))"
        }
        let elapsed = startDate.map { Date().timeIntervalSince($0) } ?? 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            // 不显示「网速」两字，只留上下行数字（副标题只放网络类型）
            MPMediaItemPropertyArtist: v.network,
            MPMediaItemPropertyAlbumTitle: "",
            MPMediaItemPropertyPlaybackDuration: 86400.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        // 紧凑态灵动岛不显示歌名，只显示封面缩略图+波形，
        // 所以把网速数字平平画进封面，岛上左边小图就能看数字，不要特效。
        // 每换一次封面系统就播翻转动画，所以数值变化不大时复用旧封面，
        // 只在档位明显变化（相对变化超 25% 或跨过 1KB 显示门槛）时才重画。
        // 横屏时封面数字隐藏（只剩深色底），转回竖屏自动恢复
        // 显示文字变了就重画：之前要变化超 25% 才换封面，紧凑态只看
        // 封面，850K/s 变 900K/s 岛上看起来就是冻住不刷新。
        // 封面数字按档位取整再比：小变化不换封面，少翻转。
        // K 档按 50K 一档、M 档按 0.5M 一档，岛上看个大概够了，
        // 精确数字看悬浮窗/主界面
        func bucket(_ bps: Double) -> Double {
            if bps < 1024 { return 0 }
            let kb = bps / 1024
            if kb < 1000 { return max(1024, (kb / 50).rounded() * 50 * 1024) }
            let mb = kb / 1024
            return (mb * 2).rounded() / 2 * 1024 * 1024
        }
        let downBucket = bucket(v.down), upBucket = bucket(v.up)
        let downText = compact(downBucket, mbps: v.mbps)
        let upText = compact(upBucket, mbps: v.mbps)
        let artworkChanged = cachedArtwork == nil
            || hidden != cachedArtworkHidden
            || v.mbps != cachedArtworkMbps
            || fontScale != cachedArtworkScale
            || opacity != cachedArtworkOpacity
            || displayMode != cachedArtworkMode
            || upColorHex != cachedArtworkUpColor
            || downColorHex != cachedArtworkDownColor
            || downText != cachedArtworkDownText
            || upText != cachedArtworkUpText
        if artworkChanged {
            cachedArtwork = Self.artwork(down: downBucket, up: upBucket, mbps: v.mbps, hidden: hidden,
                                         scale: fontScale, opacity: opacity, mode: displayMode,
                                         upColorHex: upColorHex, downColorHex: downColorHex)
            cachedArtworkDown = v.down
            cachedArtworkUp = v.up
            cachedArtworkDownText = downText
            cachedArtworkUpText = upText
            cachedArtworkMbps = v.mbps
            cachedArtworkHidden = hidden
            cachedArtworkScale = fontScale
            cachedArtworkOpacity = opacity
            cachedArtworkMode = displayMode
            cachedArtworkUpColor = upColorHex
            cachedArtworkDownColor = downColorHex
        }
        // 歌名、网络、封面都没变就不重复提交，免得系统反复刷新/翻转。
        // LC 里也不再每秒重写夺回（那正是翻转太快的来源）；
        // 被抖音占走就让它占，用户手动重开封面岛再夺回。
        if !force && !artworkChanged && title == lastTitle && v.network == lastNetwork {
            return
        }
        lastSubmitAt = Date()
        lastTitle = title
        lastNetwork = v.network
        let opts = AVAudioSession.sharedInstance().categoryOptions
        diagMessage = "封面岛：已写入 · 标题 \(title.isEmpty ? "（空）" : title) · 引擎\(engine.isRunning ? "运行中" : "未运行") · \(opts.contains(.mixWithOthers) ? "混音(不上岛!)" : "非混音")"
        info[MPMediaItemPropertyArtwork] = cachedArtwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    /// 设置改了大小/透明度/颜色时立即按新设置重画一次
    func refreshArtwork() {
        cachedArtwork = nil
        lastTitle = ""
        updateNowPlaying(force: true)
    }

    /// 把上下行数字画进封面：左上传右下载，一行紧凑数字如
    /// 850K/s、1M/s，无箭头（用户明确不要箭头）。紧凑态缩略图
    /// 很小，字必须够大够粗，黑底才看得清。
    private static func artwork(down: Double, up: Double, mbps: Bool, hidden: Bool = false,
                                scale: Double = 1.0, opacity: Double = 1.0,
                                mode: SpeedDisplayMode = .both,
                                upColorHex: String = SpeedColor.defaultUpHex,
                                downColorHex: String = SpeedColor.defaultDownHex) -> MPMediaItemArtwork {
        let size = CGSize(width: 600, height: 600)
        func text(_ bps: Double) -> String {
            mbps ? FormatSpeed.speed(bps, mbps: true) : FormatSpeed.compact(bps)
        }
        let d = text(down), u = text(up)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if hidden { return }
            // 数字永远整组居中：一侧小于 1K 隐藏时剩下的居中，
            // 两侧都隐藏只剩黑底。无箭头，左上传右下载靠颜色区分。
            let upRGB = SpeedColor.rgb(upColorHex)
            let downRGB = SpeedColor.rgb(downColorHex)
            let upColor = UIColor(red: upRGB.r, green: upRGB.g, blue: upRGB.b, alpha: 1)
            let downColor = UIColor(red: downRGB.r, green: downRGB.g, blue: downRGB.b, alpha: 1)
            var parts: [(String, UIColor)] = []
            if mode.showUp && !u.isEmpty { parts.append((u, upColor)) }
            if mode.showDown && !d.isEmpty { parts.append((d, downColor)) }
            if parts.isEmpty { parts.append(("•", UIColor.gray)) }
            // 上下两行大字：紧凑态封面缩略图只有一小块，
            // 一行挤两个数字太小看不清（用户反馈）。上传上行、
            // 下载下行，每行字号拉满宽度，黑底粗字。
            let lineH = size.height / CGFloat(max(parts.count, 1))
            for (i, part) in parts.enumerated() {
                var fontSize: CGFloat = 260 * scale
                var line = NSAttributedString()
                var ts = CGSize.zero
                repeat {
                    let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy)
                    line = NSAttributedString(string: part.0, attributes: [
                        .font: font,
                        .foregroundColor: part.1.withAlphaComponent(opacity),
                        .strokeColor: UIColor.black,
                        .strokeWidth: -2.0,
                    ])
                    ts = line.size()
                    fontSize -= 8
                } while (ts.width > size.width - 24 || ts.height > lineH - 8) && fontSize > 40
                line.draw(at: CGPoint(x: (size.width - ts.width) / 2,
                                      y: lineH * CGFloat(i) + (lineH - ts.height) / 2))
            }
        }
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }

    // MARK: 远程控制（灵动岛/锁屏上的播放暂停按钮）
    private func registerRemoteCommands() {
        guard !commandsRegistered else { return }
        commandsRegistered = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.player.isPlaying { self.pause() } else { self.resume() }
            }
            return .success
        }
        center.stopCommand.isEnabled = true
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.stop() }
            return .success
        }
        // 没有上一首/下一首/进度拖动，关掉免得岛上出现没用按钮
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
    }

    private func pause() {
        guard isOn else { return }
        player.pause()
        MPNowPlayingInfoCenter.default().playbackState = .paused
    }

    var isPlayingNow: Bool { player.isPlaying && engine.isRunning }
    func ensureKeepalive() {
        guard isOn, !isPlayingNow else { return }
        resume()
    }
    func applyMixWithOthersSetting() {
        guard isOn else { return }
        WangsuAudioSession.activate(mixWithOthers: mixWithOthers)
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
    }
    private func resume() {
        guard isOn else { return }
        WangsuAudioSession.activate(mixWithOthers: mixWithOthers)
        if !engine.isRunning { try? engine.start() }
        player.play()
        updateNowPlaying()
    }

    // MARK: 电话/别的软件抢音频时，被打断后尽量自己恢复
    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            Task { @MainActor in
                guard let self, self.isOn else { return }
                if type == .ended, shouldResume { self.resume() }
            }
        }
    }
}
