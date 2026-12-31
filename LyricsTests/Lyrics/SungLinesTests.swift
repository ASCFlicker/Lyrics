import Testing
@testable import Lyrics

struct SungLinesTests {
    @Test func emptyAndPlainLyricsNeverHighlight() {
        #expect(PlaybackCoordinator.sungLines(at: 0, in: []) == 0..<0)
        let plain = LRCParser.plainLines("one\ntwo")
        #expect(PlaybackCoordinator.sungLines(at: 6_000, in: plain) == 0..<0)
    }

    @Test func seeksAcrossSharedStartsBreaksAndOutro() {
        let lines = LRCParser.parse("""
        [00:01.250]one
        [00:01.250]two
        [00:03.000]
        [00:09.000]three
        [00:10.000]four
        [00:10.000]five
        [00:12.000]
        """)
        for (ms, expected) in [
            (1_249, 0..<0), (1_250, 0..<2), (2_999, 0..<2), (3_000, 2..<2),
            (12_000, 5..<5), (10_000, 3..<5), (9_999, 2..<3), (9_000, 2..<3),
            (8_999, 2..<2), (0, 0..<0),
        ] {
            #expect(PlaybackCoordinator.sungLines(at: ms, in: lines) == expected)
        }
    }

    @Test func matchesLinearLookupAroundEveryBoundary() {
        var lines: [LyricLine] = []
        var positions = [-1, 0, 100_000]
        for group in 0..<41 {
            let ms = group * 1_013
            let end = group.isMultiple(of: 3) ? ms + 537 : nil
            for _ in 0...(group % 5) {
                lines.append(LyricLine(id: lines.count, time: Double(ms) / 1000, text: "line",
                                       endTime: end.map { Double($0) / 1000 }))
            }
            for boundary in [ms, ms + 537] {
                positions += [boundary - 1, boundary, boundary + 1]
            }
        }

        for ms in positions {
            let seconds = Double(ms) / 1000
            let next = lines.prefix { $0.time <= seconds }.count
            var start = next
            if next > 0, seconds < (lines[next - 1].endTime ?? .infinity) {
                while start > 0, lines[start - 1].time == lines[next - 1].time {
                    start -= 1
                }
            }
            #expect(PlaybackCoordinator.sungLines(at: ms, in: lines) == start..<next)
        }
    }
}
