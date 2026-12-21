import Foundation
import AVFoundation
import AVKit
import UIKit
import Combine
import CoreMedia
import CoreVideo

/// 画中画悬浮窗（AVPlayer 方案）：把网速数字渲染成图，写成 2 秒的本地
/// mp4 片段，AVQueuePlayer 连续播放，再用 AVPlayerLayer 的画中画显示。
/// 之前自写 AVSampleBufferDisplayLayer 喂帧在 LiveContainer 里一直黑屏，
/// 换成系统最成熟的视频播放画中画路线。
///
/// 稳定性要点（v0152 又黑屏后重做）：
/// - 片段 2 秒、4 帧，每帧用 CMSampleBuffer 明确写 duration=0.5 秒。
///   之前用 PixelBufferAdaptor 只给 PTS 不给时长，片段实际时长可能只有
///   0.5 秒，1 秒生成一段跟不上消耗，队列播空小窗就黑。
/// - 片段入队前先预加载（isPlayable/duration），没加载好的不入队，
///   避免队列切到未就绪片段时黑屏等待。
/// - automaticallyWaitsToMinimizeStalling=false，本地片段不等缓冲。
/// - 队列空/当前片段失败/生成失败时立刻塞兜底片段，绝不让小窗播空。
/// - 宽高对齐 16 的倍数（H.264 硬解友好）；一次开启期间尺寸固定，
///   大小档位改了关掉重开才生效，避免队列里混不同尺寸片段黑屏。
/// 小窗可拖动、可缩放；占用画中画，跟视频类 App 的画中画冲突。
/// LC 悬浮宿主视图：图层本身就是 AVSampleBufferDisplayLayer
/// （Apple 示例/Blink 等成熟项目的写法），而不是普通视图挂子图层——
/// 挂子图层时系统画中画可能只拿到宿主视图的黑底，帧不进小窗。
final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

@MainActor
final class PiPWindow: NSObject, ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var errorMessage: String?
    /// 界面诊断行：LC 黑屏时截图一眼看出喂帧到哪一步
    @Published private(set) var diagMessage: String?
    /// LC guest 里写 mp4 片段+AVQueuePlayer 那条路实测黑屏（只有控件没数字），
    /// LC 改走 AVSampleBufferDisplayLayer 直接喂帧（Blink 等成熟项目同路线，
    /// 不经文件和硬件编码）；真装版保持原片段路线不动。
    var isLiveContainer: Bool { RuntimeEnvironment.isLiveContainerGuest }

    var fontScale: Double = 1.25
    var opacity: Double = 1.0
    /// 悬浮窗背景透明度 0-1，默认 1（背景最实），跟数字透明度分开
    var backgroundOpacity: Double = 1.0
    var displayMode: SpeedDisplayMode = .both
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
    /// 真自定义：宽度占屏幕百分比 0.30-0.95，高度比例=高/宽
    var widthPercent: Double = 0.45
    var heightRatio: Double = 0.42
    var mixWithOthers: Bool = WangsuAudioSession.savedMixWithOthers
    var valueProvider: (@MainActor () -> (down: Double, up: Double, fps: Double, network: String, mbps: Bool))?

    private var player: AVQueuePlayer?
    private var playerLayer: AVPlayerLayer?
    private var sampleLayer: AVSampleBufferDisplayLayer?
    private nonisolated(unsafe) var timebase: CMTimebase?
    private var fedFrameCount = 0
    private var controller: AVPictureInPictureController?
    private var hostView: UIView?
    private var timer: Timer?
    private var segmentFiles: [(url: URL, date: Date)] = []
    private var generating = false
    private var generatingSince: Date?
    private var fallbackURL: URL?
    private var consecutiveFailures = 0
    /// 本次开启锁定的帧尺寸（大小档位改了下次开启才生效）
    private var activeWidth = 0
    private var activeHeight = 0
    // 无声音频保活：片段只有视频轨、播放器又静音时，切桌面后系统会挂起
    // 进程，定时器停了队列播完画中画就消失。跟灵动岛一样循环无声音频，
    // 后台也能继续生成片段喂队列。
    private let engine = AVAudioEngine()
    private let silentNode = AVAudioPlayerNode()
    private var possibleObservation: NSKeyValueObservation?
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// 现在就想进画中画（刚开启/正切后台）；点画中画回到软件后置 false，
    /// 只留内嵌预览，下次切后台再自动进，避免在软件里反复弹小窗。
    private var wantsPiPNow = false
    /// 画中画正在停止（用户关掉/点回软件）时禁止定时器抢着重启
    private var suppressRestart = false
    private var restoringToApp = false

    private static func aligned16(_ v: Double) -> Int {
        max(16, Int((v / 16).rounded()) * 16)
    }
    /// 系统画中画有最小高度（约 64pt）：窗口太扁时系统会按最小高度等比
    /// 把宽度拉长（15% 高度比例实测被拉成整屏宽大黑条，长度滑杆像没生效）。
    /// 所以实际高度比例有下限：保证目标宽度下高度不低于约 64pt，
    /// 长度滑杆改多少，窗口就按多少宽开，不再被系统拉长。
    static let minWindowHeight: Double = 64
    var effectiveHeightRatio: Double {
        let screenW = Double(UIScreen.main.bounds.width)
        let w = screenW * min(max(widthPercent, 0.25), 0.80)
        return min(0.85, max(min(max(heightRatio, 0.15), 0.60), Self.minWindowHeight / max(w, 1)))
    }
    private var targetWidth: Int {
        // 旧版帧宽钳在 960-1440px：25% 和 45% 算出来都是 960，滑杆白改。
        // 现在帧宽跟目标宽度成正比（3 倍渲染保清晰），滑杆立刻反映到帧尺寸。
        let screenW = Double(UIScreen.main.bounds.width)
        return Self.aligned16(max(320, min(1440, screenW * min(max(widthPercent,0.25),0.80) * 3)))
    }
    private var targetHeight: Int {
        Self.aligned16(Double(targetWidth) * effectiveHeightRatio)
    }
    private var frameWidth: Int { activeWidth > 0 ? activeWidth : targetWidth }
    private var frameHeight: Int { activeHeight > 0 ? activeHeight : targetHeight }
    /// 尺寸滑杆改完：开着就自动重启悬浮窗按新尺寸开（防抖由调用方做）
    func restartIfOn() {
        guard isOn else { return }
        stop()
        // 等旧画中画完全停掉再开新的，开太快会被系统拒绝、新尺寸不生效；
        // 失败再补开一次。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, !self.isOn else { return }
            self.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, !self.isOn, self.errorMessage != nil else { return }
                self.errorMessage = nil
                self.start()
            }
        }
    }

    func start() {
        guard !isOn else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            errorMessage = "这台设备不支持画中画"
            return
        }
        do {
            // 跟灵动岛保活用同一个模式，别切 moviePlayback 把岛的会话顶掉；
            // 默认 .mixWithOthers，无声音频不暂停抖音等其他软件
            try WangsuAudioSession.configure(mixWithOthers: mixWithOthers)
            try startSilentLoop()
        } catch {
            errorMessage = "开启失败：\(error.localizedDescription)"
            return
        }
        errorMessage = nil
        consecutiveFailures = 0
        activeWidth = targetWidth
        activeHeight = targetHeight
        DeviceOrientationMonitor.shared.start()
        wantsPiPNow = true
        suppressRestart = false
        restoringToApp = false
        isOn = true
        observeLifecycle()
        if isLiveContainer { startSampleBuffer() } else { Task { await startAsync() } }
    }

    private func startAsync() async {
        // 先生成第一段（兼兜底片段）并预加载，队列里有货再开画中画
        guard let first = await makeSegment(), let firstItem = await makeItem(url: first) else {
            errorMessage = "生成悬浮窗视频失败"
            teardown()
            return
        }
        guard isOn else { return }
        fallbackURL = first
        let queue = AVQueuePlayer(items: [firstItem])
        queue.actionAtItemEnd = .advance
        // 本地片段不要等缓冲，等待就是黑屏
        queue.automaticallyWaitsToMinimizeStalling = false
        // 不能 isMuted：静音的纯视频播放切后台会被系统停掉，音量 0 即可
        queue.isMuted = false
        queue.volume = 0
        queue.allowsExternalPlayback = false
        queue.usesExternalPlaybackWhileExternalScreenIsActive = false
        queue.preventsDisplaySleepDuringVideoPlayback = false
        player = queue
        attachHostView(player: queue)
        guard let layer = playerLayer else {
            errorMessage = "悬浮窗开启失败：找不到窗口"
            teardown(); return
        }
        guard let c = AVPictureInPictureController(playerLayer: layer) else {
            errorMessage = "悬浮窗开启失败：系统不支持画中画"
            teardown(); return
        }
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
        // isPictureInPicturePossible 变真之前调 startPictureInPicture 是
        // 无声无息没反应的（只剩内嵌预览、切桌面就没了），必须等就绪再启动，
        // 定时器里也会重试兜底。
        possibleObservation = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.tryStartPiP() }
        }
        queue.play()
        // 预生成第二段垫底，生成失败就塞兜底片段，队列永远不空
        if let second = await makeSegment(), let secondItem = await makeItem(url: second) {
            queue.insert(secondItem, after: nil)
        } else if let fb = fallbackURL, let fbItem = await makeItem(url: fb) {
            queue.insert(fbItem, after: nil)
        }
        startTimer()
        tryStartPiP()
    }

    /// 就绪了才启动画中画；没就绪等 KVO/定时器重试，不硬调。
    /// 图层没 readyForDisplay 时启动，小窗出来也是黑的，一并等。
    private func tryStartPiP() {
        let layerReady = sampleLayer != nil ? fedFrameCount > 0
                                            : playerLayer?.isReadyForDisplay == true
        guard isOn, wantsPiPNow, !suppressRestart,
              let c = controller, !c.isPictureInPictureActive,
              c.isPictureInPicturePossible, layerReady else { return }
        if player?.rate == 0 { player?.play() }
        c.startPictureInPicture()
    }

    func stop() {
        wantsPiPNow = false
        suppressRestart = true
        controller?.stopPictureInPicture()
        teardown()
    }

    private func teardown() {
        isOn = false
        wantsPiPNow = false
        timer?.invalidate(); timer = nil
        possibleObservation?.invalidate(); possibleObservation = nil
        for o in lifecycleObservers { NotificationCenter.default.removeObserver(o) }
        lifecycleObservers = []
        silentNode.stop()
        engine.stop()
        player?.pause()
        player?.removeAllItems()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        sampleLayer?.sampleBufferRenderer.flush()
        sampleLayer?.removeFromSuperlayer()
        sampleLayer = nil
        timebase = nil
        fedFrameCount = 0
        hostView?.removeFromSuperview()
        hostView = nil
        controller = nil
        fallbackURL = nil
        activeWidth = 0
        activeHeight = 0
        for f in segmentFiles { try? FileManager.default.removeItem(at: f.url) }
        segmentFiles = []
    }

    // MARK: 无声音频保活（同灵动岛办法，后台定时器才能继续喂片段）
    private func startSilentLoop() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else {
            throw NSError(domain: "wangsu.pip", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "音频格式创建失败"])
        }
        let frames: AVAudioFrameCount = 44100
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw NSError(domain: "wangsu.pip", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "音频缓冲创建失败"])
        }
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for ch in 0..<Int(format.channelCount) {
                memset(channels[ch], 0, Int(frames) * MemoryLayout<Float>.stride)
            }
        }
        if silentNode.engine == nil {
            engine.attach(silentNode)
            engine.connect(silentNode, to: engine.mainMixerNode, format: format)
        }
        engine.mainMixerNode.outputVolume = 0
        if !engine.isRunning { try engine.start() }
        silentNode.stop()
        silentNode.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        silentNode.play()
    }

    /// 切后台前就把画中画顶起来（自动进画中画也要靠内嵌播放中），
    /// 回前台只恢复播放，不主动弹小窗。
    private func observeLifecycle() {
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOn else { return }
                self.wantsPiPNow = true
                self.suppressRestart = false
                if self.player?.rate == 0 { self.player?.play() }
                self.tryStartPiP()
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOn else { return }
                self.wantsPiPNow = true
                if self.player?.rate == 0 { self.player?.play() }
                self.tryStartPiP()
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            Task { @MainActor in
                guard let self, self.isOn,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended,
                      shouldResume else { return }
                WangsuAudioSession.activate(mixWithOthers: self.mixWithOthers)
                if !self.engine.isRunning { try? self.engine.start() }
                self.silentNode.play()
                self.player?.play()
            }
        })
        // 片段播完/播失败立刻补货，别等定时器下一拍队列已经空了
        lifecycleObservers.append(center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.enqueueNextSegment() }
        })
        lifecycleObservers.append(center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOn, let player = self.player else { return }
                if player.items().count > 1 {
                    player.advanceToNextItem()
                } else {
                    player.removeAllItems()
                    await self.insertFallback()
                }
                player.play()
            }
        })
    }

    /// 设置改了：下一段（2 秒内）自动按新设置生成；尺寸改动走 restartIfOn。
    func refresh() { repositionHostView(); if isLiveContainer { enqueueSampleFrame() } }
    func applyMixWithOthersSetting() {
        guard isOn else { return }
        WangsuAudioSession.activate(mixWithOthers: mixWithOthers)
        if !engine.isRunning { try? engine.start() }
        if !silentNode.isPlaying { silentNode.play() }
        player?.volume = 0
        if player?.rate == 0 { player?.play() }
    }
    /// 外部每秒戳一下：补片段+重试启动，后台定时器被系统拖慢时兜底
    func poke() {
        guard isOn else { return }
        ensureKeepalive()
        Task { @MainActor in await self.enqueueNextSegment() }
    }
    var isPlayingNow: Bool { engine.isRunning && silentNode.isPlaying }
    func ensureKeepalive() {
        guard isOn, !isPlayingNow else { return }
        WangsuAudioSession.activate(mixWithOthers: self.mixWithOthers)
        if !engine.isRunning { try? engine.start() }
        silentNode.play()
        if player?.rate == 0 { player?.play() }
    }

    private func attachHostView(player: AVQueuePlayer) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.first?.windows.first else { return }
        // 宿主视图必须真实可见（alpha=0 会让画中画黑屏），放左下角小预览
        let v = UIView()
        v.backgroundColor = .black
        v.layer.cornerRadius = 8
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        v.layer.addSublayer(layer)
        window.addSubview(v)
        hostView = v
        playerLayer = layer
        repositionHostView()
        window.bringSubviewToFront(v)
    }

    /// 预览位置按当前窗口尺寸摆（改分辨率/旋转后别跑到屏幕外，
    /// 图层不在可见区画中画也会黑）
    private func repositionHostView() {
        guard let v = hostView, let window = v.superview else { return }
        // 宿主视图尺寸就是目标悬浮窗尺寸（旧版写死 160 宽，系统按这个
        // 尺寸加最小高度放大，长度滑杆传不到窗口上）
        let screenW = window.bounds.width
        let w = screenW * CGFloat(min(max(widthPercent, 0.25), 0.80))
        let h = max(w * CGFloat(effectiveHeightRatio), CGFloat(Self.minWindowHeight))
        v.frame = CGRect(x: 12, y: window.bounds.height - h - 100, width: w, height: h)
        playerLayer?.frame = v.bounds
        // LC 宿主视图的图层本身就是显示图层，frame 由视图决定，
        // 再设成 bounds 会把位置清零跑到左上角
        if let sl = sampleLayer, sl !== v.layer { sl.frame = v.bounds }
    }

    private func startTimer() {
        timer?.invalidate()
        // 0.4 秒一拍：补货和重试启动都比 1 秒及时，队列不容易播空
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.enqueueNextSegment() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: LC 直喂帧路线（AVSampleBufferDisplayLayer）
    private func startSampleBuffer() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.first?.windows.first else {
            errorMessage = "悬浮窗开启失败：找不到窗口"
            teardown(); return
        }
        let v = SampleBufferHostView()
        v.backgroundColor = .black
        v.layer.cornerRadius = 8
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        let layer = v.displayLayer
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        if #available(iOS 17.0, *) {
            layer.preventsDisplaySleepDuringVideoPlayback = true
        }
        window.addSubview(v)
        hostView = v
        sampleLayer = layer
        repositionHostView()
        window.bringSubviewToFront(v)
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &tb)
        if let tb {
            CMTimebaseSetTime(tb, time: .zero)
            CMTimebaseSetRate(tb, rate: 1)
            layer.controlTimebase = tb
            timebase = tb
        }
        // 先喂几帧让图层有画面，再建控制器（空图层建 PiP 小窗就是黑条）
        isOn = true
        enqueueSampleFrame()
        enqueueSampleFrame()
        enqueueSampleFrame()
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.requiresLinearPlayback = true
        controller = c
        possibleObservation = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.tryStartPiP() }
        }
        startTimer()
        tryStartPiP()
    }

    private func enqueueSampleFrame() {
        guard isOn, let layer = sampleLayer else { return }
        if layer.sampleBufferRenderer.status == .failed {
            layer.sampleBufferRenderer.flush()
        }
        let v = valueProvider?() ?? (down: 0, up: 0, fps: 0, network: "", mbps: false)
        let hidden = DeviceOrientationMonitor.shared.refresh()
        let image = renderImage(down: v.down, up: v.up, mbps: v.mbps, hidden: hidden)
        let pts = timebase.map { CMTimebaseGetTime($0) } ?? .zero
        guard let buffer = makePixelBuffer(image: image, width: frameWidth, height: frameHeight),
              let sample = makeSampleBuffer(pixelBuffer: buffer, pts: pts,
                                            duration: CMTime(value: 1, timescale: 2)) else {
            diagMessage = "LC 悬浮：帧生成失败"
            return
        }
        // 立刻显示这一帧，不等时间戳对齐（等对齐正是黑屏/冻帧的常见原因）
        if let arr = CMSampleBufferGetSampleAttachmentsArray(
                sample, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0),
                                     to: NSMutableDictionary.self)
            dict[kCMSampleAttachmentKey_DisplayImmediately as String] = NSNumber(value: true)
        }
        // 自检：数帧里亮像素，区分「图本身黑」还是「系统没显示」
        var bright = 0
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var y = 0
            while y < frameHeight {
                var x = 0
                while x < frameWidth * 4 {
                    if ptr[y * row + x] > 60 || ptr[y * row + x + 1] > 60
                        || ptr[y * row + x + 2] > 60 { bright += 1 }
                    x += 16
                }
                y += 4
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        layer.sampleBufferRenderer.enqueue(sample)
        fedFrameCount += 1
        let err = layer.sampleBufferRenderer.error?.localizedDescription ?? "无"
        diagMessage = "LC 悬浮：已喂 \(fedFrameCount) 帧 · 渲染状态 \(layer.sampleBufferRenderer.status.rawValue) · 亮像素 \(bright) · 错误 \(err)"
    }

    /// 预加载片段再入队：能播、时长正常才用，坏片段直接丢
    private func makeItem(url: URL) async -> AVPlayerItem? {
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let duration = (try? await asset.load(.duration)) ?? .zero
        guard playable, duration.seconds > 1 else { return nil }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1
        return item
    }

    private func insertFallback() async {
        guard let player, let fb = fallbackURL,
              let item = await makeItem(url: fb) else { return }
        player.insert(item, after: nil)
        if player.rate == 0 { player.play() }
    }

    private func enqueueNextSegment() async {
        if isLiveContainer {
            guard isOn else { return }
            tryStartPiP()
            repositionHostView()
            enqueueSampleFrame()
            return
        }
        guard isOn, let player else { return }
        // 每拍重试启动画中画（就绪晚/切后台时没顶起来都能补上）
        tryStartPiP()
        repositionHostView()
        // 当前片段坏了就跳过，别卡在黑帧上
        if let current = player.currentItem, current.status == .failed {
            if player.items().count > 1 {
                player.advanceToNextItem()
            } else {
                player.removeAllItems()
                await insertFallback()
            }
        }
        if player.rate == 0, player.currentItem != nil { player.play() }
        // 队列空了先塞兜底片段顶住，再生成新片段
        if player.items().isEmpty {
            await insertFallback()
        }
        // 生成卡住超 6 秒就放行重试，别让 generating 永久挡住刷新
        // （队列只剩兜底片段循环，数字就冻住了）
        if generating, let since = generatingSince, Date().timeIntervalSince(since) > 6 {
            generating = false
        }
        guard !generating else { return }
        // 队列保持 2 段（约 4 秒垫底），数字滞后小又不播空
        guard player.items().count < 2 else { cleanupOldSegments(); return }
        if let url = await makeSegment(), let item = await makeItem(url: url) {
            consecutiveFailures = 0
            errorMessage = nil
            player.insert(item, after: nil)
            if player.rate == 0 { player.play() }
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                errorMessage = "悬浮窗片段生成失败，正在用兜底画面顶住"
            }
            if player.items().count < 2 { await insertFallback() }
        }
        cleanupOldSegments()
    }

    private func cleanupOldSegments() {
        // 清理 60 秒前的片段文件（兜底片段不删，队列里最多垫 6 秒，
        // 60 秒前的肯定不在队列里了）
        let cutoff = Date().addingTimeInterval(-60)
        segmentFiles.removeAll { f in
            if f.date < cutoff, f.url != fallbackURL {
                try? FileManager.default.removeItem(at: f.url)
                return true
            }
            return false
        }
    }

    /// 把当前网速数字写成 2 秒 mp4 片段（4 帧、每帧明确 0.5 秒），
    /// 返回文件地址；任何一步失败都返回 nil 并清掉半成品文件。
    private func makeSegment() async -> URL? {
        guard !generating else { return nil }
        generating = true
        generatingSince = Date()
        defer { generating = false; generatingSince = nil }
        let v = valueProvider?() ?? (down: 0, up: 0, fps: 0, network: "", mbps: false)
        let hidden = DeviceOrientationMonitor.shared.refresh()
        let image = renderImage(down: v.down, up: v.up, mbps: v.mbps, hidden: hidden)
        let w = frameWidth, h = frameHeight
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wangsu-pip-\(UUID().uuidString).mp4")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_500_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 4,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        // 片段只加视频轨，不加音频轨；播放器音量固定 0
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        // 同一张图写 4 帧，每帧新建像素缓冲并明确时长 0.5 秒，
        // 片段总时长实打实 2 秒（之前只给 PTS，时长可能只有 0.5 秒）
        for i in 0..<4 {
            guard let buffer = makePixelBuffer(image: image, width: w, height: h),
                  let sample = makeSampleBuffer(pixelBuffer: buffer,
                                                pts: CMTime(value: CMTimeValue(i), timescale: 2),
                                                duration: CMTime(value: 1, timescale: 2)) else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            var waited = 0
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed || waited > 200 {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
                waited += 1
            }
            guard input.append(sample) else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                return nil
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        segmentFiles.append((url: url, date: Date()))
        return url
    }

    private func makeSampleBuffer(pixelBuffer: CVPixelBuffer,
                                  pts: CMTime, duration: CMTime) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
            let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(duration: duration,
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer) == noErr else { return nil }
        return sampleBuffer
    }

    private func makePixelBuffer(image: UIImage, width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pixelBuffer = pb, let cg = image.cgImage else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(
                data: base, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // 先铺黑底：背景带透明度时按黑底合成（H.264 视频没有透明通道，
        // 系统画中画会把透明合成黑，调低背景透明度=背景变淡接近黑）
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // 不要上下翻转：加了 translate+scale(y:-1) 实测数字整个上下镜像
        // 倒置（单位跑到上面）。直接画就是正的。
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }

    /// 左边上传、右边下载，一行紧凑数字如 850K/s、1M/s，无箭头；
    /// 横屏时只画底色不画数字。
    private func renderImage(down: Double, up: Double, mbps: Bool, hidden: Bool) -> UIImage {
        let size = CGSize(width: frameWidth, height: frameHeight)
        func text(_ bps: Double) -> String {
            mbps ? FormatSpeed.speed(bps, mbps: true) : FormatSpeed.compact(bps)
        }
        let d = text(down), u = text(up)
        let displayMode = self.displayMode
        let fontScale = self.fontScale
        let opacity = self.opacity
        let backgroundOpacity = min(max(self.backgroundOpacity, 0), 1)
        let upColorHex = self.upColorHex
        let downColorHex = self.downColorHex
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1
        // 必须不透明：非不透明渲染写进 H.264 后整窗黑屏（用户实测）。
        // 背景透明度只靠背景色变暗实现，调低接近纯黑，不能透出底下软件。
        rendererFormat.opaque = true
        return UIGraphicsImageRenderer(size: size, format: rendererFormat).image { ctx in
            UIColor(red: 0.02 * backgroundOpacity,
                    green: 0.06 * backgroundOpacity,
                    blue: 0.10 * backgroundOpacity, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if hidden { return }
            // 数字永远整组居中（用户要求一直居中）：两侧都有时
            // 上传+下载拼成一组居中，一侧小于 1K 隐藏时剩下的居中，
            // 两侧都隐藏只剩底色。无箭头，左上传右下载靠颜色区分。
            let upRGB = SpeedColor.rgb(upColorHex)
            let downRGB = SpeedColor.rgb(downColorHex)
            let upColor = UIColor(red: upRGB.r, green: upRGB.g, blue: upRGB.b, alpha: 1)
            let downColor = UIColor(red: downRGB.r, green: downRGB.g, blue: downRGB.b, alpha: 1)
            var parts: [(String, UIColor)] = []
            if displayMode.showUp && !u.isEmpty { parts.append((u, upColor)) }
            if displayMode.showDown && !d.isEmpty { parts.append((d, downColor)) }
            // 两侧都小于 1K 时留小圆点占位，别整窗纯黑像黑屏
            if parts.isEmpty { parts.append(("•", UIColor.gray)) }
            if !parts.isEmpty {
                var fontSize: CGFloat = 88 * min(fontScale, 1.35) * (size.height / 200)
                var line = NSAttributedString()
                var ts = CGSize.zero
                repeat {
                    let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy)
                    let m = NSMutableAttributedString()
                    for (i, part) in parts.enumerated() {
                        if i > 0 {
                            m.append(NSAttributedString(string: "  ", attributes: [.font: font]))
                        }
                        m.append(NSAttributedString(string: part.0, attributes: [
                            .font: font,
                            .foregroundColor: part.1.withAlphaComponent(opacity),
                        ]))
                    }
                    line = m
                    ts = line.size()
                    fontSize -= 4
                } while (ts.width > size.width - 40 || ts.height > size.height * 0.74) && fontSize > 24
                line.draw(at: CGPoint(x: (size.width - ts.width) / 2,
                                      y: (size.height - ts.height) / 2))
            }
        }
    }
}

extension PiPWindow: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self, pictureInPictureController === self.controller else { return }
            self.isOn = true
        }
    }
    nonisolated func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        // 正在停止时别让定时器抢着重启（用户关小窗会被立刻顶回来）
        Task { @MainActor [weak self] in
            guard let self, pictureInPictureController === self.controller else { return }
            self.suppressRestart = true
        }
    }
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // 点小窗回到软件：只收回内嵌预览保持开启，下次切桌面再自动进画中画
        Task { @MainActor [weak self] in
            guard let self, pictureInPictureController === self.controller else { return }
            self.restoringToApp = true
            self.wantsPiPNow = false
        }
        completionHandler(true)
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self, pictureInPictureController === self.controller else { return }
            if self.restoringToApp {
                self.restoringToApp = false
                self.suppressRestart = false
                self.wantsPiPNow = false
                if self.isOn, self.player?.rate == 0 { self.player?.play() }
            } else {
                self.teardown()
            }
        }
    }
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, pictureInPictureController === self.controller else { return }
            if UIApplication.shared.applicationState == .active {
                self.errorMessage = "画中画开启失败：\(error.localizedDescription)"
                self.teardown()
            } else {
                // 后台启动被系统拒绝时别整组拆掉：保持内嵌播放和保活，
                // 下次切后台再自动进；先停重试免得每秒失败刷屏
                self.suppressRestart = true
                self.wantsPiPNow = false
                if self.player?.rate == 0 { self.player?.play() }
            }
        }
    }
}


extension PiPWindow: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        if let tb = timebase { CMTimebaseSetRate(tb, rate: playing ? 1 : 0) }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool {
        if let tb = timebase { return CMTimebaseGetRate(tb) == 0 }
        return false
    }
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping @Sendable () -> Void) {
        completionHandler()
    }
}
