#!/bin/bash
# Synthetic SwiftUI cost of 1200 playback ticks (4 minutes), announced and held back. Shows no
# window: it lays out the production mini progress line in a detached hosting view, without
# drawing. "announced" is how a hidden window behaved before SightGate.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{
    printf 'import Combine\nimport SwiftUI\n'
    sed -n '/^final class SightGate /,/^}/p; /^final class PlaybackClock:/,/^}/p' Lyrics/Playback/PlaybackCoordinator.swift | sed 's/^final class/@MainActor final class/'
    sed -n '/^struct ProgressAnimation:/,/^}/p' Lyrics/Views/PlaybackViews.swift
    sed -n '/^struct MiniPlayerProgress:/,/^}/p' Lyrics/Views/Shell/MiniPlayer.swift
    cat <<'SWIFT'
@main struct Benchmark {
    @MainActor static func run(inSight: Bool) -> (changes: Int, ms: Double) {
        let clock = PlaybackClock()
        let host = NSHostingView(rootView: MiniPlayerProgress(clock: clock, durationMs: 240_000).frame(width: 320, height: 24))
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 24)
        func settle() {
            RunLoop.main.run(until: Date())
            host.layoutSubtreeIfNeeded()
        }
        settle()
        var changes = 0
        let subscription = clock.objectWillChange.sink { changes += 1 }
        clock.sight.setInSight(inSight)
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        for tick in 1...1200 {
            clock.progressMs = tick * 200
            precondition(clock.progressMs == tick * 200)
            settle()
        }
        let ms = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
        let hidden = changes
        clock.sight.setInSight(true)
        precondition(changes == (inSight ? 1200 : 1), "one change on coming back, only if any were missed")
        subscription.cancel()
        return (hidden, ms)
    }

    @MainActor static func main() {
        _ = run(inSight: true)
        for (name, inSight) in [("announced", true), ("held back", false)] {
            let runs = (0..<5).map { _ in run(inSight: inSight) }
            let median = runs.map(\.ms).sorted()[2]
            print("\(name): \(runs[0].changes) changes, median \(String(format: "%.1f", median)) ms CPU / 1200 ticks")
        }
    }
}
SWIFT
} > "$work/Clock.swift"
swiftc -j2 -module-cache-path "$work/modules" -O -parse-as-library "$work/Clock.swift" -o "$work/bench"
"$work/bench"
