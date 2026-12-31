import Foundation

enum LRCParser {
    private static let timestamp = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)

    /// Anyone can add lyrics to LRCLIB. These are far more than any song has, and little enough to show.
    static let maxBytes = 1_000_000, maxLines = 2_000, maxLineLength = 1_000, maxShownBytes = 300_000

    static func limited(_ lines: [LyricLine]) -> [LyricLine] {
        var bytes = 0
        return lines.prefix(maxLines).map { line in
            guard line.text.utf8.count > maxLineLength else { return line }
            return LyricLine(
                id: line.id, time: line.time, text: String(line.text.prefix(maxLineLength)),
                isSynced: line.isSynced, endTime: line.endTime
            )
        }.prefix {
            bytes += $0.text.utf8.count
            return bytes <= maxShownBytes
        }.map { $0 }
    }

    /// Parses LRC lines like `[mm:ss.xx]text` (or `.xxx`, or `:xx`), including lines sung at
    /// several times, written `[00:12.00][01:30.00]text`. An empty timestamped line marks when
    /// the line before it ends, an `[offset:+500]` header shifts every time, and enhanced LRC's
    /// word timings (`<00:12.34>`) are left out of the text.
    static func parse(_ syncedLyrics: String) -> [LyricLine] {
        guard let timestamp, syncedLyrics.utf8.count <= maxBytes else { return [] }

        /// A timestamp and the text sung from then; empty text is an end marker.
        struct Entry {
            var time: TimeInterval
            let text: String
            /// Position in the file, so lines sharing a time keep their order.
            let order: Int

            var isEndMarker: Bool { text.isEmpty }
            /// By time, then text before an end marker at the same time (that marker ends nothing,
            /// since the line before lasts until this one anyway), then file order.
            var sortKey: (TimeInterval, Int, Int) { (time, isEndMarker ? 1 : 0, order) }
        }

        var entries: [Entry] = []
        // From the `[offset:]` header; positive shows the lyrics earlier.
        var offsetMs = 0

        // A byte order mark would keep the first line's timestamp from being at its start.
        let trimmable = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for raw in syncedLyrics.components(separatedBy: .newlines) {
            guard entries.count < maxLines else { break }
            let trimmed = raw.trimmingCharacters(in: trimmable)
            guard !trimmed.isEmpty else { continue }

            if let (time, text) = singleTimestamp(in: trimmed) {
                entries.append(Entry(time: time, text: cleanText(text), order: entries.count))
                continue
            }

            // Every timestamp at the start of the line; the text follows the last one.
            var times: [TimeInterval] = []
            var textStart = trimmed.startIndex
            while times.count < maxLines, let match = timestamp.firstMatch(
                in: trimmed,
                options: .anchored,
                range: NSRange(textStart..., in: trimmed)
            ), let tagRange = Range(match.range, in: trimmed) {
                times.append(time(of: match, in: trimmed))
                textStart = tagRange.upperBound
            }

            guard !times.isEmpty else {
                if let milliseconds = offsetMilliseconds(in: trimmed) {
                    offsetMs = milliseconds
                }
                continue
            }

            let text = cleanText(trimmed[textStart...])
            for time in times {
                entries.append(Entry(time: time, text: text, order: entries.count))
            }
        }

        // The offset applies to every time, wherever the header is in the file.
        let shift = TimeInterval(offsetMs) / 1000
        for index in entries.indices {
            entries[index].time = max(0, entries[index].time - shift)
        }
        entries.sort { $0.sortKey < $1.sortKey }

        var lines: [LyricLine] = []
        for (index, entry) in entries.enumerated() where !entry.isEndMarker {
            // An end marker right after the line (and any lines sharing its time) is when it ends.
            var endTime: TimeInterval?
            if let next = entries[(index + 1)...].first(where: { $0.time > entry.time }), next.isEndMarker {
                endTime = next.time
            }
            lines.append(LyricLine(id: lines.count, time: entry.time, text: entry.text, endTime: endTime))
        }
        return limited(lines)
    }

    /// LRC files often mark an instrumental with a line of just "♪". Such a line ends the one
    /// before it, as an empty timestamped line does, rather than being sung itself, so it's
    /// dropped and the line before gets its end time. Ids are renumbered to stay in order.
    static func markingNoteBreaks(_ lines: [LyricLine]) -> [LyricLine] {
        guard lines.contains(where: { $0.isSynced && isNoteOnly($0.text) }) else { return lines }
        var marked: [LyricLine] = []
        for line in lines {
            guard line.isSynced, isNoteOnly(line.text) else {
                marked.append(line)
                continue
            }
            // The line before ends here, with any sharing its time, unless marked to end sooner.
            if let last = marked.last, last.time < line.time {
                for index in marked.indices where marked[index].time == last.time {
                    marked[index].endTime = min(marked[index].endTime ?? line.time, line.time)
                }
            }
        }
        return marked.enumerated().map { index, line in
            LyricLine(id: index, time: line.time, text: line.text, isSynced: line.isSynced, endTime: line.endTime)
        }
    }

    private static let musicNotes: Set<Character> = ["♪", "♫", "♬", "♩", "🎵", "🎶"]

    /// Whether `text` is only music notes, perhaps with spaces or punctuation around them.
    private static func isNoteOnly(_ text: String) -> Bool {
        text.contains { musicNotes.contains($0) }
            && text.allSatisfy { musicNotes.contains($0) || $0.isWhitespace || $0.isPunctuation }
    }

    static func plainLines(_ plainLyrics: String) -> [LyricLine] {
        guard plainLyrics.utf8.count <= maxBytes else { return [] }
        return limited(plainLyrics
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: Double($0.offset) * 5, text: $0.element, isSynced: false) })
    }

    /// Fast path for a single [mm:ss.xx] or [mm:ss.xxx]. Leave other forms, repeated
    /// tags and non-character boundaries to the full matcher.
    private static func singleTimestamp(in line: String) -> (TimeInterval, Substring)? {
        var bytes = line[...].utf8
        func digit() -> Int? {
            guard let byte = bytes.popFirst(), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
            return Int(byte - UInt8(ascii: "0"))
        }
        func pair() -> Int? {
            guard let tens = digit(), let units = digit() else { return nil }
            return tens * 10 + units
        }

        guard bytes.popFirst() == UInt8(ascii: "["), let minutes = pair(),
              bytes.popFirst() == UInt8(ascii: ":"), let seconds = pair(),
              bytes.popFirst() == UInt8(ascii: "."), let fraction = pair() else { return nil }
        var ms = fraction * 10
        if bytes.first != UInt8(ascii: "]") {
            guard let last = digit() else { return nil }
            ms += last
        }
        guard bytes.popFirst() == UInt8(ascii: "]"), bytes.first != UInt8(ascii: "["),
              let start = String.Index(bytes.startIndex, within: line) else { return nil }
        return (Double(minutes * 60 + seconds) + Double(ms) / 1000, line[start...])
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

    /// The milliseconds in an `[offset:+500]` header, or nil if `line` isn't one. Over an hour
    /// is a mistake that would move every line out of reach of any song.
    private static func offsetMilliseconds(in line: String) -> Int? {
        let prefix = "[offset:"
        guard line.lowercased().hasPrefix(prefix), line.hasSuffix("]") else { return nil }
        let hour = 60 * 60 * 1000
        return Int(line.dropFirst(prefix.count).dropLast().trimmingCharacters(in: .whitespaces))
            .flatMap { (-hour...hour).contains($0) ? $0 : nil }
    }

    /// A line's text without enhanced LRC's word timings (`<00:12.34>`, `<00:12:34>`), and
    /// without the extra spaces they leave behind.
    private static func cleanText(_ text: Substring) -> String {
        // Ordinary lyrics have neither word timings nor runs of whitespace.
        var previousSpace = false
        for scalar in text.unicodeScalars {
            let space = scalar.properties.isWhitespace
            if scalar == "<" || (previousSpace && space) {
                return cleanWordTimingsAndSpaces(text)
            }
            previousSpace = space
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func cleanWordTimingsAndSpaces(_ text: Substring) -> String {
        text
            .replacingOccurrences(of: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#, with: "", options: .regularExpression)
            // A run keeps its first character, so a lone ideographic space in CJK lyrics stays as written.
            .replacingOccurrences(of: #"(\s)\s+"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
