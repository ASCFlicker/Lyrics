// From the repository root:
// swiftc -O -whole-module-optimization Lyrics/Lyrics/{LyricLine,LRCParser}.swift Benchmarks/lrc-parser/main.swift -o /tmp/lrc-bench
// /tmp/lrc-bench
import Foundation

func song(_ count: Int, text: (Int) -> String) -> String {
    let lines = (0..<count).map { i in
        let seconds = i * 3
        return String(format: "[%02d:%02d.25]", seconds / 60, seconds % 60) + text(i)
    }
    return (["[ar:Example]", "[offset:+100]"] + lines).joined(separator: "\r\n")
}

func measure(_ name: String, _ input: String, repeats: Int) {
    let expected = LRCParser.parse(input)
    precondition(!expected.isEmpty)
    // Use process CPU time to exclude waits for other builds on the same machine.
    var samples = [Double]()
    for _ in 0..<9 {
        var count = 0
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        for _ in 0..<repeats {
            count += autoreleasepool { LRCParser.parse(input).count }
        }
        let elapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
        precondition(count == expected.count * repeats)
        samples.append(Double(elapsed) / Double(repeats) / 1_000_000)
    }
    print(name, expected.count, "lines", String(format: "%.4f CPU ms/parse (median)", samples.sorted()[4]))
}

measure("ordinary", song(80) { "A little test line number \($0) goes here" }, repeats: 25)
measure("multilingual", song(80) { "第\($0)行　안녕하세요 café 🌤️" }, repeats: 25)
measure("enhanced", song(80) { "<00:00.25>First  <00:01.50>word \($0)" }, repeats: 25)
measure("long", song(2000) { "A little test line number \($0) goes here" }, repeats: 1)
