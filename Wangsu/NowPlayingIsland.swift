import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine
import CoreMotion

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

    /// 由 NetworkMonitor 提供最新数值，岛内 1 秒定时器拉取
    /// 数字大小倍率 / 透明度，设置页滑杆调整并持久化
    var fontScale: Double = 1.0
    var opacity: Double = 1.0
    /// 显示模式：上传+下载/只看上传/只看下载
    var displayMode: SpeedDisplayMode = .both
    /// 上传/下载数字颜色（十六进制，设置里可改）
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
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
    private var cachedArtworkMbps = false
    private var cachedArtworkHidden = false
    private var cachedArtworkScale: Double = -1
    private var cachedArtworkOpacity: Double = -1
    private var cachedArtworkMode: SpeedDisplayMode?
    private var cachedArtworkUpColor = ""
    private var cachedArtworkDownColor = ""
    private var lastTitle = ""
    private var lastNetwork = "\u{0}"

    func start() {
        guard !isOn else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // .playback 才能后台保活并显示在灵动岛/锁屏正在播放
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            try startSilentLoop()
        } catch {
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
        startDate = Date()
        registerRemoteCommands()
        observeInterruptions()
        updateNowPlaying()
        startTimer()
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        timer?.invalidate(); timer = nil
        player.stop()
        engine.stop()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

    // MARK: 每 2 秒更新歌名里的网速（太频繁会让封面一直翻转）
    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func compact(_ bytesPerSec: Double, mbps: Bool) -> String {
        // 小于 1KB/s 不显示数字，固定占位 --，免得小数字跳来跳去
        if bytesPerSec < 1024 { return "--" }
        return FormatSpeed.speed(bytesPerSec, mbps: mbps).replacingOccurrences(of: " ", with: "")
    }

    /// 当前是否横屏：靠重力感应判断手机物理方向（本软件竖屏锁定，
    /// 场景方向在别的软件横屏时也不会变，之前就是因此没生效）
    var isLandscapeNow: Bool {
        DeviceOrientationMonitor.shared.refresh()
    }

    func updateNowPlaying() {
        guard isOn else { return }
        let v = valueProvider?() ?? (down: 0, up: 0, fps: 0, network: "", mbps: false)
        let hidden = isLandscapeNow
        var titleParts: [String] = []
        // 不显示上下箭头标签，只留数字（左上传右下载，靠位置和颜色区分）
        if displayMode.showUp { titleParts.append(compact(v.up, mbps: v.mbps)) }
        if displayMode.showDown { titleParts.append(compact(v.down, mbps: v.mbps)) }
        var title = hidden ? "" : titleParts.joined(separator: " ")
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
        func bigChange(_ new: Double, _ old: Double) -> Bool {
            if (new < 1024) != (old < 1024) { return true }
            if new < 1024 { return false }
            return abs(new - old) > max(old * 0.25, 5120)
        }
        let artworkChanged = cachedArtwork == nil
            || hidden != cachedArtworkHidden
            || v.mbps != cachedArtworkMbps
            || fontScale != cachedArtworkScale
            || opacity != cachedArtworkOpacity
            || displayMode != cachedArtworkMode
            || upColorHex != cachedArtworkUpColor
            || downColorHex != cachedArtworkDownColor
            || bigChange(v.down, cachedArtworkDown)
            || bigChange(v.up, cachedArtworkUp)
        if artworkChanged {
            cachedArtwork = Self.artwork(down: v.down, up: v.up, mbps: v.mbps, hidden: hidden,
                                         scale: fontScale, opacity: opacity, mode: displayMode,
                                         upColorHex: upColorHex, downColorHex: downColorHex)
            cachedArtworkDown = v.down
            cachedArtworkUp = v.up
            cachedArtworkMbps = v.mbps
            cachedArtworkHidden = hidden
            cachedArtworkScale = fontScale
            cachedArtworkOpacity = opacity
            cachedArtworkMode = displayMode
            cachedArtworkUpColor = upColorHex
            cachedArtworkDownColor = downColorHex
        }
        // 歌名、网络、封面都没变就不重复提交，免得系统反复刷新/翻转
        if !artworkChanged && title == lastTitle && v.network == lastNetwork {
            return
        }
        lastTitle = title
        lastNetwork = v.network
        info[MPMediaItemPropertyArtwork] = cachedArtwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    /// 设置改了大小/透明度/颜色时立即按新设置重画一次
    func refreshArtwork() {
        cachedArtwork = nil
        lastTitle = ""
        updateNowPlaying()
    }

    /// 把上下行数字画进封面，照真装版截图样式：左上传右下载，
    /// 数字在上（白字），箭头+单位在下（上传箭头蓝、下载箭头绿、单位小灰）。
    /// 紧凑态缩略图很小，字必须够大够粗，黑底才看得清。
    private static func artwork(down: Double, up: Double, mbps: Bool, hidden: Bool = false,
                                scale: Double = 1.0, opacity: Double = 1.0,
                                mode: SpeedDisplayMode = .both,
                                upColorHex: String = SpeedColor.defaultUpHex,
                                downColorHex: String = SpeedColor.defaultDownHex) -> MPMediaItemArtwork {
        let size = CGSize(width: 400, height: 400)
        func parts(_ bps: Double) -> (value: String, unit: String) {
            // 小于 1KB/s 显示固定占位 --，位置不跳动
            if bps < 1024 { return ("--", mbps ? "Mbps" : "K/s") }
            let s = FormatSpeed.speed(bps, mbps: mbps)
            let split = s.split(separator: " ", maxSplits: 1)
            var unit = split.count > 1 ? String(split[1]) : ""
            // 单位照截图缩写：KB/s 显示 K/s，MB/s 显示 M/s
            unit = unit.replacingOccurrences(of: "KB/s", with: "K/s")
                       .replacingOccurrences(of: "MB/s", with: "M/s")
            return (String(split.first ?? "0"), unit)
        }
        let d = parts(down), u = parts(up)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // 横屏隐藏：只画底色，不画数字
            if hidden { return }

            func drawHalf(value: String, unit: String, arrow: String,
                          arrowColor: UIColor, centerX: CGFloat) {
                let halfWidth = mode == .both ? size.width / 2 : size.width
                // 上行数字：白字，数字长了自动缩字塞进自己半边
                var fontSize: CGFloat = (mode == .both ? 118 : 150) * scale
                var valueAttrs: [NSAttributedString.Key: Any] = [:]
                var valueSize = CGSize.zero
                repeat {
                    valueAttrs = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                        .foregroundColor: UIColor.white.withAlphaComponent(opacity),
                    ]
                    valueSize = (value as NSString).size(withAttributes: valueAttrs)
                    fontSize -= 8
                } while valueSize.width > halfWidth - 12 && fontSize > 36
                // 下行箭头+单位：箭头蓝/绿，单位小灰
                let unitFontSize: CGFloat = (mode == .both ? 52 : 64) * scale
                let arrowAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: unitFontSize, weight: .semibold),
                    .foregroundColor: arrowColor.withAlphaComponent(opacity),
                ]
                let unitAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: unitFontSize, weight: .semibold),
                    .foregroundColor: UIColor.gray.withAlphaComponent(opacity),
                ]
                let arrowSize = (arrow as NSString).size(withAttributes: arrowAttrs)
                let unitSize = (unit as NSString).size(withAttributes: unitAttrs)
                let gap: CGFloat = 4
                let unitLineWidth = arrowSize.width + gap + unitSize.width
                let totalHeight = valueSize.height + max(arrowSize.height, unitSize.height)
                let topY = (size.height - totalHeight) / 2
                (value as NSString).draw(
                    at: CGPoint(x: centerX - valueSize.width / 2, y: topY),
                    withAttributes: valueAttrs)
                let unitY = topY + valueSize.height
                var x = centerX - unitLineWidth / 2
                (arrow as NSString).draw(at: CGPoint(x: x, y: unitY), withAttributes: arrowAttrs)
                x += arrowSize.width + gap
                (unit as NSString).draw(at: CGPoint(x: x, y: unitY), withAttributes: unitAttrs)
            }

            // 左边上传（蓝箭头）、右边下载（绿箭头）；只看一个时单个居中放大
            let blue = UIColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1)
            let green = UIColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1)
            if mode == .both {
                drawHalf(value: u.value, unit: u.unit, arrow: "↑", arrowColor: blue,
                         centerX: size.width * 0.25)
                drawHalf(value: d.value, unit: d.unit, arrow: "↓", arrowColor: green,
                         centerX: size.width * 0.75)
            } else if mode == .upOnly {
                drawHalf(value: u.value, unit: u.unit, arrow: "↑", arrowColor: blue,
                         centerX: size.width * 0.5)
            } else {
                drawHalf(value: d.value, unit: d.unit, arrow: "↓", arrowColor: green,
                         centerX: size.width * 0.5)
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

    private func resume() {
        guard isOn else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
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
