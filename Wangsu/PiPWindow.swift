import Foundation
import AVFoundation
import AVKit
import UIKit
import Combine
import CoreMedia
import CoreVideo

/// 画中画悬浮窗：把网速数字画成视频帧，用系统画中画小窗显示。
/// 小窗可拖动、可缩放，切到别的 App 也能看；代价是占用画中画，
/// 跟视频类 App 的画中画冲突（同时只能开一个）。
/// 数字设置（颜色/大小/透明度/显示模式/横屏隐藏/小于1KB显示--）
/// 跟灵动岛共用同一套，设置页改了这里立即生效。
@MainActor
final class PiPWindow: NSObject, ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var errorMessage: String?

    var fontScale: Double = 1.0
    var opacity: Double = 1.0
    var displayMode: SpeedDisplayMode = .both
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
    /// 悬浮窗大小档位：0.7 小 / 1.0 中 / 1.4 大（改帧尺寸，系统按视频尺寸定窗大小；
    /// 窗口本身也能双指缩放，这是系统画中画自带的手势）
    var windowScale: Double = 1.0
    /// 由 NetworkMonitor 提供最新数值，每秒拉取画一帧
    var valueProvider: (@MainActor () -> (down: Double, up: Double, fps: Double, network: String, mbps: Bool))?

    private var displayLayer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var hostView: UIView?
    private var timer: Timer?
    private var startDate: Date?
    private var frameIndex: Int64 = 0

    private var frameWidth: Int { Int(640 * windowScale) }
    private var frameHeight: Int { Int(200 * windowScale) }

    func start() {
        guard !isOn else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            errorMessage = "这台设备不支持画中画"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            errorMessage = "开启失败：\(error.localizedDescription)"
            return
        }
        errorMessage = nil
        // 每次开启换新图层：旧图层一旦进 failed 状态会一直黑屏
        displayLayer.flushAndRemoveImage()
        displayLayer.removeFromSuperlayer()
        displayLayer = AVSampleBufferDisplayLayer()
        DeviceOrientationMonitor.shared.start()
        attachHostView()
        setupTimebase()
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = false
        controller = c
        startDate = Date()
        frameIndex = 0
        enqueueFrame()
        startTimer()
        // 先喂一帧、等系统确认能开画中画再启动，太早调用会静默失败
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let c = self.controller else { return }
            if c.isPictureInPicturePossible {
                c.startPictureInPicture()
            } else {
                self.errorMessage = "画中画暂时开不了，稍等一下再点一次"
                self.teardown()
            }
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
        teardown()
    }

    private func teardown() {
        isOn = false
        timer?.invalidate(); timer = nil
        displayLayer.flush()
        hostView?.removeFromSuperview()
        hostView = nil
        controller = nil
    }

    /// 设置改了立即重画一帧
    func refresh() {
        if isOn || controller != nil { enqueueFrame() }
    }

    // MARK: 宿主视图（画中画要求图层在界面层级里，放一个几乎看不见的小块）
    private func attachHostView() {
        guard hostView == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.first?.windows.first else { return }
        let v = UIView(frame: CGRect(x: 0, y: window.bounds.height - 60,
                                     width: 160 * windowScale, height: 50 * windowScale))
        v.alpha = 1.0
        v.isUserInteractionEnabled = false
        displayLayer.frame = v.bounds
        displayLayer.videoGravity = .resizeAspect
        v.layer.addSublayer(displayLayer)
        window.addSubview(v)
        window.sendSubviewToBack(v)
        hostView = v
    }

    private func setupTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        guard status == noErr, let tb = timebase else { return }
        CMTimebaseSetTime(tb, time: .zero)
        CMTimebaseSetRate(tb, rate: 1.0)
        displayLayer.controlTimebase = tb
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueFrame() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: 画一帧网速数字并喂给画中画
    private func enqueueFrame() {
        let v = valueProvider?() ?? (down: 0, up: 0, fps: 0, network: "", mbps: false)
        let hidden = DeviceOrientationMonitor.shared.refresh()
        guard let pixelBuffer = makePixelBuffer(down: v.down, up: v.up, mbps: v.mbps, hidden: hidden) else { return }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format) == noErr,
              let fmt = format else { return }
        // 时间戳必须跟图层 timebase 同一个时钟：用 timebase 当前时间，
        // 之前用 Date() 算的秒数跟 timebase 对不齐，帧被排到未来/过去一直不显示（黑屏）
        let now = displayLayer.controlTimebase.map { CMTimebaseGetTime($0) }
            ?? CMTime(seconds: startDate.map { Date().timeIntervalSince($0) } ?? 0,
                      preferredTimescale: 600)
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: 1, preferredTimescale: 600),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, formatDescription: fmt,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer) == noErr,
              let sb = sampleBuffer else { return }
        // 立即显示，不等时间戳排期（1 帧/秒的直播式画面）
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                     to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if displayLayer.status == .failed {
            displayLayer.flushAndRemoveImage()
            setupTimebase()
        }
        displayLayer.enqueue(sb)
        frameIndex += 1
    }

    private func makePixelBuffer(down: Double, up: Double, mbps: Bool, hidden: Bool) -> CVPixelBuffer? {
        let w = frameWidth, h = frameHeight
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            // 画中画是系统进程合成，没有 IOSurface 的帧送过去是黑的
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pixelBuffer = pb else { return nil }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey,
                              CGColorSpaceCreateDeviceRGB(), .shouldPropagate)
        let image = renderImage(down: down, up: up, mbps: mbps, hidden: hidden)
        guard let cg = image.cgImage else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(
                data: base, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // CGContext 原点在左下，翻过来再画图
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return pixelBuffer
    }

    /// 左边上传、右边下载，只留数字不画箭头；小于 1KB/s 显示 --；
    /// 横屏时只画底色不画数字。
    private func renderImage(down: Double, up: Double, mbps: Bool, hidden: Bool) -> UIImage {
        let size = CGSize(width: frameWidth, height: frameHeight)
        func parts(_ bps: Double) -> (value: String, unit: String) {
            if bps < 1024 { return ("--", "") }
            let s = FormatSpeed.speed(bps, mbps: mbps)
            let split = s.split(separator: " ", maxSplits: 1)
            return (String(split.first ?? "0"), split.count > 1 ? String(split[1]) : "")
        }
        let d = parts(down), u = parts(up)
        // image(actions:) 是 @escaping 闭包，里面不能隐式引用 self 的属性，先取成本地值
        let displayMode = self.displayMode
        let fontScale = self.fontScale
        let opacity = self.opacity
        let upColorHex = self.upColorHex
        let downColorHex = self.downColorHex
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.02, green: 0.06, blue: 0.10, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if hidden { return }
            if displayMode == .both {
                UIColor(white: 1, alpha: 0.18 * opacity).setFill()
                ctx.fill(CGRect(x: size.width / 2 - 1, y: 24, width: 2, height: size.height - 48))
            }
            func drawHalf(value: String, unit: String, color: UIColor, centerX: CGFloat) {
                let halfWidth = displayMode == .both ? size.width / 2 : size.width
                var fontSize: CGFloat = (displayMode == .both ? 104 : 128) * fontScale * (size.height / 200)
                var attrs: [NSAttributedString.Key: Any] = [:]
                var ts = CGSize.zero
                repeat {
                    attrs = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .heavy),
                        .foregroundColor: color.withAlphaComponent(opacity),
                    ]
                    ts = (value as NSString).size(withAttributes: attrs)
                    fontSize -= 6
                } while ts.width > halfWidth - 24 && fontSize > 30
                (value as NSString).draw(
                    at: CGPoint(x: centerX - ts.width / 2,
                                y: (size.height - ts.height) / 2 - 12),
                    withAttributes: attrs)
                if !unit.isEmpty {
                    let unitAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 30 * (size.height / 200), weight: .semibold),
                        .foregroundColor: color.withAlphaComponent(opacity * 0.75),
                    ]
                    let us = (unit as NSString).size(withAttributes: unitAttrs)
                    (unit as NSString).draw(
                        at: CGPoint(x: centerX - us.width / 2,
                                    y: (size.height + ts.height) / 2 - 16),
                        withAttributes: unitAttrs)
                }
            }
            let upRGB = SpeedColor.rgb(upColorHex)
            let downRGB = SpeedColor.rgb(downColorHex)
            let upColor = UIColor(red: upRGB.r, green: upRGB.g, blue: upRGB.b, alpha: 1)
            let downColor = UIColor(red: downRGB.r, green: downRGB.g, blue: downRGB.b, alpha: 1)
            if displayMode == .both {
                drawHalf(value: u.value, unit: u.unit, color: upColor, centerX: size.width * 0.25)
                drawHalf(value: d.value, unit: d.unit, color: downColor, centerX: size.width * 0.75)
            } else if displayMode == .upOnly {
                drawHalf(value: u.value, unit: u.unit, color: upColor, centerX: size.width * 0.5)
            } else {
                drawHalf(value: d.value, unit: d.unit, color: downColor, centerX: size.width * 0.5)
            }
        }
    }
}

// MARK: 画中画播放代理（直播流：没有进度条可拖）
extension PiPWindow: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension PiPWindow: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.isOn = true
            self?.enqueueFrame()
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.teardown() }
    }
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorMessage = "画中画开启失败：\(error.localizedDescription)"
            self?.teardown()
        }
    }
}
