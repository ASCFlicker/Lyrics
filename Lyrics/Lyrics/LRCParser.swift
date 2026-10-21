import Foundation

enum LRCParser {
    /// Parses LRC lines like `[mm:ss.xx]text` (or `.xxx`, or `:xx`), including lines sung at
    /// several times, written `[00:12.00][01:30.00]text`.
    static func parse(_ syncedLyrics: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var lines: [LyricLine] = []
        let rawLines = syncedLyrics.components(separatedBy: .newlines)

        // A byte order mark would keep the first line's timestamp from being at its start.
        let trimmable = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: trimmable)
            guard !trimmed.isEmpty else { continue }

            // Every timestamp at the start of the line; the text follows the last one.
            var times: [TimeInterval] = []
            var textStart = trimmed.startIndex
            while let match = regex.firstMatch(
                in: trimmed,
                options: .anchored,
                range: NSRange(textStart..., in: trimmed)
            ), let tagRange = Range(match.range, in: trimmed) {
                times.append(time(of: match, in: trimmed))
                textStart = tagRange.upperBound
            }

            let text = trimmed[textStart...].trimmingCharacters(in: .whitespaces)
            guard !times.isEmpty, !text.isEmpty else { continue }

            for time in times {
                lines.append(LyricLine(id: lines.count, time: time, text: text))
            }
        }

        return lines.sorted { $0.time < $1.time }
    }

    static func plainLines(_ plainLyrics: String) -> [LyricLine] {
        plainLyrics
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: Double($0.offset) * 5, text: $0.element, isSynced: false) }
    }

    /// Seconds for a matched `[mm:ss.xx]` tag.
    private static func time(of match: NSTextCheckingResult, in string: String) -> TimeInterval {
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: string).map { String(string[$0]) }
        }
        let minutes = group(1).flatMap(Double.init) ?? 0
        let seconds = group(2).flatMap(Double.init) ?? 0
        let fraction = group(3).map { digits in
            (Double(digits.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0) / 1000.0
        } ?? 0
        return minutes * 60 + seconds + fraction
    }
}
