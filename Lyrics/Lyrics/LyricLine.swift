import Foundation

struct LyricLine: Identifiable, Equatable, Hashable, Codable {
    let id: Int
    let time: TimeInterval
    let text: String
    /// False for plain lyrics, whose times are evenly spaced placeholders.
    var isSynced = true
}
