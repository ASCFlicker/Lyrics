import Testing
@testable import Lyrics

struct LRCParserTests {
    @Test func singleTagsPreserveUnicodeAndCleanEnhancedText() {
        let input = "\u{feff}[01:02.34] 朝　🌤️ café\r\n"
            + "[01:03.005] <01:03.005>첫　 <01:04:20>단어\u{2028}"
            + "[01:05.00]a\t  b <literal>"
        #expect(LRCParser.parse(input) == [
            LyricLine(id: 0, time: 62.34, text: "朝　🌤️ café"),
            LyricLine(id: 1, time: 63.005, text: "첫　단어"),
            LyricLine(id: 2, time: 65, text: "a\tb <literal>"),
        ])
    }

    @Test func mixedTagsShareOrderingOffsetAndEndMarkers() {
        let input = """
        [00:00.25]first
        [0:00.5][123:00:50]repeated
        [00:00.500]
        [00:02]
        [offset:+500]
        """
        #expect(LRCParser.parse(input) == [
            LyricLine(id: 0, time: 0, text: "first", endTime: 1.5),
            LyricLine(id: 1, time: 0, text: "repeated", endTime: 1.5),
            LyricLine(id: 2, time: 7380, text: "repeated"),
        ])
    }

    @Test func malformedTagsAreIgnoredAndLeadingCombiningMarksSurvive() {
        let input = "[00:00.00x]bad\n[00:01.00]\u{301}joined\n[00:02.00][label]text"
        #expect(LRCParser.parse(input) == [
            LyricLine(id: 0, time: 1, text: "\u{301}joined"),
            LyricLine(id: 1, time: 2, text: "[label]text"),
        ])
    }

    // MARK: Lyrics nobody could sing

    @Test func aFloodOfLinesIsCutOff() {
        let flood = (0..<5_000).map { _ in "[00:01.00]a" }.joined(separator: "\n")
        #expect(LRCParser.parse(flood).count == LRCParser.maxLines)
        #expect(LRCParser.plainLines(String(repeating: "a\n", count: 5_000)).count == LRCParser.maxLines)
        let tags = LRCParser.parse(String(repeating: "[00:01.00]", count: 5_000) + "a").count
        #expect(tags > 0 && tags <= LRCParser.maxLines)
    }

    @Test func aLongLineIsCutShortAndSoIsWhatItsRepeatedTo() {
        let long = String(repeating: "あ", count: 5_000)
        #expect(LRCParser.parse("[00:01.00]\(long)").map(\.text.count) == [LRCParser.maxLineLength])
        let lines = LRCParser.parse(String(repeating: "[00:01.00]", count: 1_500) + long)
        #expect(lines.reduce(0) { $0 + $1.text.utf8.count } <= LRCParser.maxShownBytes)
        #expect(!lines.isEmpty)
        let far = String(repeating: "a", count: LRCParser.maxBytes + 1)
        #expect(LRCParser.parse("[00:01.00]" + far).isEmpty && LRCParser.plainLines(far).isEmpty)
    }

    /// 1,000 lines is several times the longest there are.
    @Test func realLyricsAreLeftAlone() {
        let lines = (0..<1_000).map { LyricLine(id: $0, time: Double($0), text: "Leave the light on, I'll be home before the morning \($0)") }
        #expect(LRCParser.limited(lines) == lines)
    }
}
