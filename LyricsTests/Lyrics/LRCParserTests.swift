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
}
