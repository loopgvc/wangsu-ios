
import Foundation
#if canImport(ActivityKit)
import ActivityKit
struct SpeedActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var downBytesPerSec: Double
        var upBytesPerSec: Double
        var networkName: String
        var fps: Double
        var updatedAt: Date
    }
    var title: String
}
#endif
