import Foundation

enum LRCParser {
    /// Parses LRC timestamps like `[mm:ss.xx]` or `[mm:ss.xxx]`.
    static func parse(_ syncedLyrics: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\](.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var lines: [LyricLine] = []
        let rawLines = syncedLyrics.components(separatedBy: .newlines)

        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let range = NSRange(trimmed.startIndex..., in: trimmed)
            guard let match = regex.firstMatch(in: trimmed, range: range),
                  let minutesRange = Range(match.range(at: 1), in: trimmed),
                  let secondsRange = Range(match.range(at: 2), in: trimmed),
                  let textRange = Range(match.range(at: 4), in: trimmed)
            else {
                continue
            }

            let minutes = Double(trimmed[minutesRange]) ?? 0
            let seconds = Double(trimmed[secondsRange]) ?? 0
            var fraction = 0.0
            if match.range(at: 3).location != NSNotFound,
               let fracRange = Range(match.range(at: 3), in: trimmed) {
                let fracText = String(trimmed[fracRange])
                let padded = fracText.padding(toLength: 3, withPad: "0", startingAt: 0)
                fraction = (Double(padded) ?? 0) / 1000.0
            }

            let text = String(trimmed[textRange]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            let time = minutes * 60 + seconds + fraction
            lines.append(LyricLine(id: lines.count, time: time, text: text))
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
}
