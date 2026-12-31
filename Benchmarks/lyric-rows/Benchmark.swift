import AppKit
import SwiftUI

/// Goes from line to line in the real lyrics view, in a hosting view that's in no window.
@main struct Benchmark {
    @MainActor static func main() {
        let words = "every rooftop holds a secret of its own and nobody has come to ask".split(separator: " ")
        let clock = PlaybackClock()
        for count in [60, 120] {
            let lines = (0..<count).map {
                LyricLine(id: $0, time: Double($0 * 3), text: words.prefix(2 + ($0 * 7 + $0 * $0) % 12).joined(separator: " "))
            }
            func view(_ line: Int) -> some View {
                LyricsScrollView(lines: lines, current: line..<(line + 1), clock: clock, onSelect: { _ in }, track: Track())
                    .frame(width: 360, height: 640)
            }
            let host = NSHostingView(rootView: view(0))
            host.frame = CGRect(x: 0, y: 0, width: 360, height: 640)
            func go(to line: Int) {
                host.rootView = view(line)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: .now)
            }
            for line in 0..<10 { go(to: line) }
            var samples = [Double]()
            Builds.count = 0
            for line in 10..<50 {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                go(to: line)
                samples.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
            }
            samples.sort()
            print(String(format: "%d lines: median %.2f ms main-thread CPU per line change, %.1f rows built", count, samples[20], Double(Builds.count) / 40))
        }
    }
}
