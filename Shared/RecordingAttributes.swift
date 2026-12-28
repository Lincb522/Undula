import ActivityKit
import Foundation

@available(macOS 27.3, *)
struct RecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var peakCPU: Int?
        var peakRAM: Double?
        var pressure: String
        var complete: Bool
    }
    let start: Date
    let deadline: Date
}
