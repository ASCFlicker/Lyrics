import Foundation

struct LyricLine: Identifiable, Equatable, Hashable, Codable {
    let id: Int
    let time: TimeInterval
    let text: String
    /// False for plain lyrics, whose times are evenly spaced placeholders.
    var isSynced = true
    /// When the line stops being sung, if the lyrics mark it (LRC does with an empty timestamped
    /// line before the next one, for instrumental breaks and the outro); nil means it lasts until
    /// the next line.
    var endTime: TimeInterval? = nil
}

extension LyricLine {
    /// Shown alone for a track LRCLIB marks as having no words. A label rather than something
    /// sung, so it has no language and isn't translated.
    static let instrumental = LyricLine(id: 0, time: 0, text: "Instrumental", isSynced: false)
}
