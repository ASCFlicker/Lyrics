
extension NetEaseLyricsService {
    func measure(_ kind: String, count: Int) async {
        let track = Track(id: kind, name: "", durationMs: 0, artists: [], album: Album(name: "", images: []))
        var lines: [LyricLine] = []
        var source: [RomanizedLine] = []
        var expected: [Int: String] = [:]
        for i in 0..<count {
            // Repeat the first third at the end, except in the unique exact case.
            let n = kind == "unique" ? i : i % (count * 2 / 3)
            var text = "音樂，測試第\(n)行"
            switch kind == "mixed" ? n % 10 : -1 {
            case 0:
                text = "無匹配\(n)"
            case 1:
                source.append(.init(key: "音乐测试第\(n)", romanized: "part \(n)"))
                source.append(.init(key: "行", romanized: "end"))
                expected[i] = "part \(n) end"
            case 2:
                text = "風\(n)"
                let digits = String(n).map(String.init).joined(separator: " ")
                source.append(.init(key: "北风\(n)吹", romanized: "bei feng \(digits) chui"))
                expected[i] = "feng \(digits)"
            default:
                source.append(.init(key: "音乐测试第\(n)行", romanized: "line \(i)"))
                expected[i] = "line \(n)"
            }
            lines.append(LyricLine(id: i, time: Double(i), text: text))
        }
        if kind == "empty" {
            source = []
            expected = [:]
        }
        cache[track.id] = (source, Date())
        let warm = await romanization(for: track, lines: lines)
        precondition(warm == expected)
        var wall: [Double] = []
        var cpu: [Double] = []
        for _ in 0..<11 {
            let cpuStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let start = DispatchTime.now().uptimeNanoseconds
            let answer = await romanization(for: track, lines: lines)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let work = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpuStart
            precondition(answer == expected)
            wall.append(Double(elapsed) / 1_000)
            cpu.append(Double(work) / 1_000)
        }
        print(kind, count, "median µs, wall", wall.sorted()[5], "CPU", cpu.sorted()[5])
    }
}

@main
enum Benchmark {
    static func main() async {
        for count in [90, 900] {
            for kind in ["empty", "exact", "unique", "mixed"] {
                await NetEaseLyricsService.shared.measure(kind, count: count)
            }
        }
    }
}
