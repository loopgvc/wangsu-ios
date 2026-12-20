
import Foundation
import QuartzCore
import UIKit
import Combine

@MainActor
final class FPSMonitor: ObservableObject {
    @Published var fps: Double = 0
    @Published var frameMs: Double = 0
    @Published var avgFPS: Double = 0
    @Published var minFPS: Double = 0
    @Published var maxFPS: Double = 0
    @Published var history: [Double] = []
    @Published var refreshCap: Double = 60

    private var link: CADisplayLink?
    private var frames: Int = 0
    private var windowStart: CFTimeInterval = 0
    private var samples: [Double] = []

    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(step(_:)))
        // ProMotion 机型放开到 120Hz；普通机型自动封顶
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        refreshCap = Double(UIScreen.main.maximumFramesPerSecond)
    }
    func stop() {
        link?.invalidate(); link = nil
        fps = 0; frames = 0; windowStart = 0
    }
    @objc private func step(_ l: CADisplayLink) {
        if windowStart == 0 { windowStart = l.timestamp; frames = 0; return }
        frames += 1
        let elapsed = l.timestamp - windowStart
        if elapsed >= 0.5 {
            let v = Double(frames) / elapsed
            fps = v
            frameMs = v > 0 ? 1000.0 / v : 0
            samples.append(v)
            if samples.count > 240 { samples.removeFirst(samples.count - 240) }
            avgFPS = samples.reduce(0, +) / Double(samples.count)
            minFPS = samples.min() ?? v
            maxFPS = samples.max() ?? v
            history.append(v)
            if history.count > 120 { history.removeFirst(history.count - 120) }
            frames = 0
            windowStart = l.timestamp
        }
    }
}
