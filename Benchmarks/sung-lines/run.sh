#!/bin/bash
# Run from any checkout containing the pre-change commit: bash Benchmarks/sung-lines/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
source=Lyrics/Playback/PlaybackCoordinator.swift
base=c5d8621e98671873e9f803c8a9ef6579de8f189f

# Compile both production lookups with the real model and Combine property, without starting Spotify.
{
    echo 'import Combine
import Foundation
@MainActor final class Lookup: ObservableObject {'
    sed -n '/@Published private(set) var lines:/p' "$source"
    git show "$base:$source" | sed -n '/^    private func sungLines(at /,/^    }$/p'
    sed -n '/^    nonisolated static func sungLines(at /,/^    }$/p' "$source"
    cat <<'SWIFT'
    init(_ values: [LyricLine]) { lines = values }
    func before(_ ms: Int) -> Range<Int> { sungLines(at: ms) }
    func after(_ ms: Int) -> Range<Int> { Self.sungLines(at: ms, in: lines) }
}

@main struct Benchmark {
    @MainActor static func main() {
        for count in [96, 3072] {
            // Each eight lines include a translation. Every eleventh group ends early.
            let lines = (0..<count).map { i in
                let group = i - (i + 1) / 8
                let time = Double(group) * 2.5 + 1
                return LyricLine(id: i, time: time, text: "line",
                                 endTime: group.isMultiple(of: 11) ? time + 1.5 : nil)
            }
            let lookup = Lookup(lines)
            let duration = Int(lines.last!.time * 1000) + 2500
            // Sample 32 runs of 32 consecutive 200 ms ticks distributed across the track.
            let ticks = (0..<1024).map { ($0 / 32) * duration / 32 + ($0 % 32) * 200 }
            var seed: UInt64 = 42
            let seeks = ticks.map { _ in
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % duration
            }
            for (name, positions) in [("tick", ticks), ("scrub", seeks)] {
                for ms in positions { precondition(lookup.before(ms) == lookup.after(ms)) }

                func sample(_ find: (Int) -> Range<Int>, repeats: Int) -> Double {
                    var sum = 0
                    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    for _ in 0..<repeats {
                        for ms in positions {
                            let range = find(ms)
                            sum += range.lowerBound + range.upperBound
                        }
                    }
                    let elapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
                    precondition(sum > 0)
                    return Double(elapsed) / Double(positions.count * repeats)
                }

                var before = [Double](), after = [Double]()
                for _ in 0..<7 {
                    before.append(sample(lookup.before, repeats: count == 96 ? 4 : 1))
                    after.append(sample(lookup.after, repeats: 32))
                }
                print("\(count) lines \(name) median thread CPU ns/lookup: \(Int(before.sorted()[3].rounded())) -> \(Int(after.sorted()[3].rounded()))")
            }
        }
    }
}
SWIFT
} > "$work/Lookup.swift"
swiftc -module-cache-path "$work/modules" -O -whole-module-optimization -parse-as-library Lyrics/Lyrics/LyricLine.swift "$work/Lookup.swift" -o "$work/bench"
"$work/bench"
