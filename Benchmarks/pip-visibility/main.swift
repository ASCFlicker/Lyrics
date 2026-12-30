import Foundation

// One simulated minute after lowering a mounted player. Counts draw requests, not
// ImageRenderer, video buffer, AVKit, audio or battery costs. Run with ./run.sh.
let track = Track(id: "1", name: "Test", durationMs: 180_000, artists: [Artist(name: "A")],
                  album: Album(name: "Album", images: []))
let lines = (0..<301).map { LyricLine(id: $0, time: Double($0) / 5, text: "Line \($0)") }
let host = UUID()

// The last visible tick has already drawn line zero. Exclude it from both timings.
let primed: LyricsPiPAnimator = {
    var animator = LyricsPiPAnimator()
    let frame = LyricsPiPFrame.make(track: track, lines: lines, current: 0..<1,
                                    instrumentalBreak: nil, progressMs: 0, isPlaying: true)
    _ = animator.step(to: .init(frame: frame, backdrop: nil), at: Date(timeIntervalSinceReferenceDate: 0))
    return animator
}()

struct Work: Equatable {
    var ticks = 0, draws = 0, resends = 0
}

@inline(never)
func simulate(lineMs: Int, visible: Bool, active: Bool, baseline: Bool) -> Work {
    var sources = LyricsPiPSources()
    sources.appeared(host, visible: true)
    // The original controller saw only appearance/disappearance. A lowered player
    // never disappeared, so its schedule was identical to a visible player's.
    if !baseline { sources.setVisible(visible, for: host) }
    var work = Work()
    guard sources.needsFrames(isStarting: false, isActive: active) else { return work }
    var animator = primed
    var ms = 200
    while ms <= 60_000 {
        let pace = LyricsPiPPace.current(isWindowUp: active, isScreenLocked: false, isInBackground: false)
        animator.animates = pace == .full
        let index = ms / lineMs
        let frame = LyricsPiPFrame.make(track: track, lines: lines, current: index..<(index + 1),
                                        instrumentalBreak: nil, progressMs: ms, isPlaying: true)
        work.ticks += 1
        let now = Date(timeIntervalSinceReferenceDate: Double(ms) / 1000)
        switch animator.step(to: .init(frame: frame, backdrop: nil), at: now) {
        case .draw, .animate: work.draws += 1
        case .resend: work.resends += 1
        case .wait: break
        }
        let delay = pace.interval(isAnimating: animator.isAnimating).components
        ms += Int(delay.seconds * 1000 + delay.attoseconds / 1_000_000_000_000_000)
    }
    return work
}

for (name, lineMs, visible, active) in [
    ("unchanged", 120_000, false, false), ("normal", 4_000, false, false),
    ("stress", 200, false, false), ("visible", 4_000, true, false), ("PiP", 4_000, false, true)
] {
    let old = simulate(lineMs: lineMs, visible: visible, active: active, baseline: true)
    if !active {
        precondition(old.ticks == 300 && old.draws == 60_000 / lineMs)
        precondition(old.resends == (lineMs == 200 ? 0 : 30 - old.draws))
    }
    for baseline in [true, false] {
        let expected = baseline || visible || active ? old : Work()
        let samples = (0..<9).map { _ in
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<200 {
                precondition(simulate(lineMs: lineMs, visible: visible, active: active, baseline: baseline) == expected)
            }
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 200_000
        }
        print(name, baseline ? "before" : "after", expected, String(format: "%.3f µs/min", samples.sorted()[4]))
    }
}
