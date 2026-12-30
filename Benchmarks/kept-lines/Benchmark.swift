import Foundation

@main @MainActor
struct Benchmark {
    static func main() throws {
        for count in [250, 5000] {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = KeptLines(file: folder.appending(path: "lines.json"))
            let samples = ["Don’t forget the café by the river", "広い夜の明かりを消さないで", "Quiet street\nSecond floor",
                           "An empty road under the moon", String(repeating: "garden ", count: 10)]
            try store.bringBack((0..<count).map { i in
                let track = Track(id: "\(i)", name: "Sample", durationMs: 1000, artists: [], album: Album(name: "", images: []))
                let text = i == count - 1 ? "A solitary beacon" : samples[i % samples.count]
                return KeptLine([LyricLine(id: 0, time: 0, text: text)], of: track, ink: nil)
            })
            print("\(count) lines, median thread CPU µs per call (cold / repeat), checksum")
            for query in [" d ", " don’t cafe ", " beacon ", " river absent "] {
                func search(_ raw: String) -> Int {
                    #if BASELINE
                    let hits = store.lines.lazy.compactMap { line in
                        line.ranges(of: raw.trimmingCharacters(in: .whitespacesAndNewlines)).map { FoundLine(line: line, ranges: $0) }
                    }.prefix(3).map(\.self)
                    #else
                    let hits = store.search(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                    #endif
                    return hits.reduce(0) { $0 + $1.ranges.count }
                }
                measure(query, reset: { _ = search("quiet") }, run: { search(query) })
            }
            let date = Date(timeIntervalSince1970: 1_750_000_000)
            func select(_ day: Date) -> Int {
                #if BASELINE
                let line = TodaysLine.of(store.lines, on: day)
                #else
                let line = store.todaysLine(on: day)
                #endif
                return line?.text.utf8.count ?? 0
            }
            measure("day", reset: { _ = select(date.addingTimeInterval(172800)) }, run: { select(date) })
        }
    }

    static func measure(_ name: String, reset: () -> Void, run: () -> Int) {
        var checksum = 0
        func time(_ times: Int) -> Double {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for _ in 0..<times { checksum += run() }
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1000 / Double(times)
        }
        var cold = [Double](), repeated = [Double]()
        for _ in 0..<9 {
            reset() // Evict the last query or calendar day outside the timed section.
            cold.append(time(1))
            repeated.append(time(10))
        }
        print(name, String(format: "%.3f / %.3f", cold.sorted()[4], repeated.sorted()[4]), checksum)
    }
}
