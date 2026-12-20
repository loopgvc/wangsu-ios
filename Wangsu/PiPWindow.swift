import Foundation
import Combine

/// 画中画悬浮窗（临时空壳排查编译错误，接口与完整版一致）
@MainActor
final class PiPWindow: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var errorMessage: String?
    var fontScale: Double = 1.0
    var opacity: Double = 1.0
    var displayMode: SpeedDisplayMode = .both
    var upColorHex: String = SpeedColor.defaultUpHex
    var downColorHex: String = SpeedColor.defaultDownHex
    var valueProvider: (@MainActor () -> (down: Double, up: Double, fps: Double, network: String, mbps: Bool))?
    func start() { errorMessage = "画中画暂时不可用" }
    func stop() { isOn = false }
    func refresh() {}
}
