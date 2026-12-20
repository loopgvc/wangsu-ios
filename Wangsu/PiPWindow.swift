import Foundation
import AVFoundation
import AVKit
import UIKit
import Combine
import CoreMedia
import CoreVideo

/// 画中画悬浮窗（AVPlayer 方案）：每秒把网速数字渲染成一张图，
/// 用 AVAssetWriter 写成 1 秒的本地 mp4 片段，AVQueuePlayer 连续播放，
/// 再用 AVPlayerLayer 的画中画显示。之前自写 AVSampleBufferDisplayLayer
/// 喂帧在 LiveContainer 里一直黑屏，换成系统最成熟的视频播放画中画路线。
/// 小窗可拖动、可缩放；占用画中画，跟视频类 App 的画中画冲突。
@MainActor
final class PiPWindow: NSObject, ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var errorMessage: String?

    var fontScale: Double = 1.0
    var opacity: Double = 1.0
    var displayMode: SpeedDisplayMode = .both
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
    var windowScale: Double = 1.0
    var valueProvider: (@MainActor () -> (down: Double, up: Double, fps: Double, network: String, mbps: Bool))?

    private var player: AVQueuePlayer?
    private var playerLayer: AVPlayerLayer?
    private var controller: AVPictureInPictureController?
    private var hostView: UIView?
    private var timer: Timer?
    private var segmentFiles: [(url: URL, date: Date)] = []
    private var generating = false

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
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            errorMessage = "开启失败：\(error.localizedDescription)"
            return
        }
        errorMessage = nil
        DeviceOrientationMonitor.shared.start()
        isOn = true
        Task { await startAsync() }
    }

    private func startAsync() async {
        // 先生成第一段并预生成第二段，队列里有货再开画中画，避免黑屏等待
        guard let first = await makeSegment() else {
            errorMessage = "生成悬浮窗视频失败"
            teardown()
            return
        }
        let queue = AVQueuePlayer(items: [AVPlayerItem(url: first)])
        queue.actionAtItemEnd = .advance
        queue.isMuted = true
        player = queue
        attachHostView(player: queue)
        guard let layer = playerLayer else { teardown(); return }
        guard let c = AVPictureInPictureController(playerLayer: layer) else { teardown(); return }
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
        queue.play()
        if let second = await makeSegment() {
            queue.insert(AVPlayerItem(url: second), after: nil)
        }
        startTimer()
        DispatchQueue.main.async { [weak self] in
            self?.controller?.startPictureInPicture()
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
        teardown()
    }

    private func teardown() {
        isOn = false
        timer?.invalidate(); timer = nil
        player?.pause()
        player?.removeAllItems()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        hostView?.removeFromSuperview()
        hostView = nil
        controller = nil
        for f in segmentFiles { try? FileManager.default.removeItem(at: f.url) }
        segmentFiles = []
    }

    /// 设置改了：下一段（1 秒内）自动按新设置生成，不用特殊处理
    func refresh() {}

    private func attachHostView(player: AVQueuePlayer) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.first?.windows.first else { return }
        // 宿主视图必须真实可见（alpha=0 会让画中画黑屏），放左下角小预览
        let v = UIView(frame: CGRect(x: 12, y: window.bounds.height - 150,
                                     width: 160 * windowScale, height: 50 * windowScale))
        v.backgroundColor = .black
        v.layer.cornerRadius = 8
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        let layer = AVPlayerLayer(player: player)
        layer.frame = v.bounds
        layer.videoGravity = .resizeAspectFill
        v.layer.addSublayer(layer)
        window.addSubview(v)
        window.bringSubviewToFront(v)
        hostView = v
        playerLayer = layer
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.enqueueNextSegment() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func enqueueNextSegment() async {
        guard isOn, let player, !generating else { return }
        // 队列里已有 3 段就先不加，避免数字滞后太多
        guard player.items().count < 3 else { return }
        if let url = await makeSegment() {
            player.insert(AVPlayerItem(url: url), after: nil)
            if player.rate == 0 { player.play() }
        }
        // 清理 15 秒前的片段文件
        let cutoff = Date().addingTimeInterval(-15)
        segmentFiles.removeAll { f in
            if f.date < cutoff { try? FileManager.default.removeItem(at: f.url); return true }
            return false
        }
    }

    /// 把当前网速数字写成 1 秒 mp4 片段，返回文件地址
    private func makeSegment() async -> URL? {
        guard !generating else { return nil }
        generating = true
        defer { generating = false }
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
                AVVideoAverageBitRateKey: 400_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        guard let buffer = makePixelBuffer(image: image, width: w, height: h) else {
            writer.cancelWriting()
            return nil
        }
        // 同一张图写 2 帧（0 秒、0.5 秒），片段时长 1 秒
        for t in [CMTime.zero, CMTime(value: 300, timescale: 600)] {
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            adaptor.append(buffer, withPresentationTime: t)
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

    private func makePixelBuffer(image: UIImage, width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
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
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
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
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1
        return UIGraphicsImageRenderer(size: size, format: rendererFormat).image { ctx in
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

extension PiPWindow: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.isOn = true }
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
