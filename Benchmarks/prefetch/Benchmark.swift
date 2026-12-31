// From the repo root on macOS:
// swiftc -O -whole-module-optimization Lyrics/Lyrics/{LyricLine,LRCParser,Romanizer}.swift \
//   Benchmarks/prefetch/Benchmark.swift -o /tmp/readings && /tmp/readings
// Add -D BASELINE to run the original playback path (also builds with the pre-change sources).
// Each trial times playback normalization and reading only. Warm trials first prepare the
// song outside the timer. Cold means no prefetched entry, with the system frameworks warm.
import Foundation

@main
@MainActor
struct Benchmark {
    static func main() async {
        let mixed = ["東京の駅で時計を見ています", "The station clock shows twelve minutes past",
                     "车站的钟快了三分钟", "기차가 도착했습니다", "♪", "次の電車は何時ですか"]
        for (name, texts, count) in [
            ("Latin", ["The parcel was delivered to desk number"], 48),
            ("Mixed", mixed, 60),
            ("Mixed stress", mixed, 600)
        ] {
            func makeLines() -> [LyricLine] {
                (0..<count).map { i in
                    let text = texts[i % texts.count]
                    return LyricLine(id: i, time: Double(i * 4), text: text == "♪" ? text : "\(text) \(i)")
                }
            }
            let raw = makeLines()
            let expected = await Romanizer.reading(of: LRCParser.markingNoteBreaks(raw))
            #if !BASELINE
            let prefetch = Romanizer.ReadingPrefetch()
            #endif
            var cold = [Double](), warm = [Double]()
            var coldCPU = [Double](), warmCPU = [Double]()
            for iteration in 0...11 {
                for hit in [false, true] {
                    if hit {
                        #if BASELINE
                        _ = await Romanizer.reading(of: raw)
                        #else
                        _ = await prefetch.prepare(for: "next", lines: LRCParser.markingNoteBreaks(raw))
                        #endif
                    }
                    let fetched = makeLines()
                    let cpuStart = clock()
                    let start = DispatchTime.now().uptimeNanoseconds
                    let lines = LRCParser.markingNoteBreaks(fetched)
                    #if BASELINE
                    let result = await Romanizer.reading(of: lines)
                    #else
                    let result = await prefetch.reading(for: "next", lines: lines)
                    #endif
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    let cpu = 1000 * Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC)
                    precondition(result.languages == expected.languages && result.romanized == expected.romanized)
                    if iteration == 0 { continue }
                    if hit {
                        warm.append(ms)
                        warmCPU.append(cpu)
                    } else {
                        cold.append(ms)
                        coldCPU.append(cpu)
                    }
                }
            }
            print("\(name) (\(count) raw lines), median ms, 11 trials:",
                  String(format: "cold %.4f  warm %.4f  CPU cold %.4f  CPU warm %.4f",
                         cold.sorted()[5], warm.sorted()[5], coldCPU.sorted()[5], warmCPU.sorted()[5]))
        }
    }
}
