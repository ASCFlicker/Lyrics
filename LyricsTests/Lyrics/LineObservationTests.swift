import Observation
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("Line observation", .serialized)
struct LineObservationTests {
    private final class Count: @unchecked Sendable {
        var value = 0
    }

    private let coordinator = SungLineState()

    private func reset() {
        coordinator.update(current: 0..<0, instrumentalBreak: nil)
    }

    @Test func hiddenChangesRemainReadableAndResumeEvenIfPaused() {
        let line = Count(), dots = Count()
        coordinator.setInSight(false)
        withObservationTracking { _ = coordinator.current } onChange: { line.value += 1 }
        withObservationTracking { _ = coordinator.instrumentalBreak } onChange: { dots.value += 1 }
        let pause = InstrumentalBreak(nextIndex: 3, start: 8, end: 13)
        coordinator.update(current: 1..<2, instrumentalBreak: nil)
        coordinator.update(current: 3..<3, instrumentalBreak: pause)
        #expect(coordinator.current == 3..<3)
        #expect(coordinator.instrumentalBreak == pause)
        #expect(line.value == 0)
        #expect(dots.value == 0)
        coordinator.setInSight(true)
        #expect(line.value == 1)
        #expect(dots.value == 1)
        coordinator.setInSight(false)
        let end = Count()
        withObservationTracking { _ = coordinator.instrumentalBreak } onChange: { end.value += 1 }
        coordinator.update(current: 3..<4, instrumentalBreak: nil)
        #expect(end.value == 1)
    }

    @Test func observationTracksCurrentAndBreakIndependently() {
        reset()
        defer { reset() }

        let pause = InstrumentalBreak(nextIndex: 4, start: 10, end: 16)
        coordinator.update(current: 1..<2, instrumentalBreak: pause)

        let currentOnly = Count()
        let breakOnly = Count()
        withObservationTracking { _ = coordinator.current } onChange: { currentOnly.value += 1 }
        withObservationTracking { _ = coordinator.instrumentalBreak } onChange: { breakOnly.value += 1 }
        coordinator.update(current: 2..<3, instrumentalBreak: pause)
        #expect(currentOnly.value == 1)
        #expect(breakOnly.value == 0)

        let currentAfterBreak = Count()
        let breakAfterBreak = Count()
        withObservationTracking { _ = coordinator.current } onChange: { currentAfterBreak.value += 1 }
        withObservationTracking { _ = coordinator.instrumentalBreak } onChange: { breakAfterBreak.value += 1 }
        coordinator.update(current: 2..<3, instrumentalBreak: nil)
        #expect(currentAfterBreak.value == 0)
        #expect(breakAfterBreak.value == 1)

        let currentNoop = Count()
        let breakNoop = Count()
        withObservationTracking { _ = coordinator.current } onChange: { currentNoop.value += 1 }
        withObservationTracking { _ = coordinator.instrumentalBreak } onChange: { breakNoop.value += 1 }
        coordinator.update(current: 2..<3, instrumentalBreak: nil)
        #expect(currentNoop.value == 0)
        #expect(breakNoop.value == 0)
    }

    #if os(macOS)
    @MainActor
    private final class ViewCounts {
        var unrelated = 0
        var currentOnly = 0
        var breakOnly = 0
        var both = 0
        var shownLine = 0
        var shownPosition = 0
    }

    private struct UnrelatedView: View {
        let coordinator: SungLineState
        let counts: ViewCounts
        var body: some View {
            let _ = (counts.unrelated += 1)
            VStack {
                CurrentView(coordinator: coordinator, counts: counts)
                BreakView(coordinator: coordinator, counts: counts)
                BothView(coordinator: coordinator, counts: counts)
            }
        }
    }

    private struct CurrentView: View {
        let coordinator: SungLineState
        let counts: ViewCounts
        var body: some View {
            let _ = (counts.currentOnly += 1)
            let _ = (counts.shownLine = coordinator.current.lowerBound)
            Text("\(coordinator.current.lowerBound)")
        }
    }

    private struct PositionView: View {
        @ObservedObject var clock: PlaybackClock
        let counts: ViewCounts

        var body: some View {
            let _ = (counts.shownPosition = clock.progressMs)
            Text("\(clock.progressMs)")
        }
    }

    @Test func hiddenSongAdvancesAndViewsCatchUpWithoutAnotherTick() async {
        let counts = ViewCounts()
        let clock = PlaybackClock()
        let window = await HostedWindow(size: CGSize(width: 200, height: 120)) {
            VStack {
                CurrentView(coordinator: coordinator, counts: counts)
                PositionView(clock: clock, counts: counts)
            }
        }
        defer { window.close() }
        let lines = (0..<12).map { LyricLine(id: $0, time: Double($0) * 3.5, text: "Line") }
        let initial = counts.currentOnly
        clock.setInSight(false)
        coordinator.setInSight(false)
        for tick in 1...105 {
            clock.update(tick * 200)
            let sung = PlaybackCoordinator.sungLines(at: clock.progressMs, in: lines)
            coordinator.update(current: sung, instrumentalBreak: nil)
        }
        await window.settle()
        #expect(clock.progressMs == 21_000)
        #expect(coordinator.current == 6..<7)
        #expect(counts.currentOnly == initial)
        #expect(counts.shownLine == 0)
        #expect(counts.shownPosition == 0)

        coordinator.setInSight(true)
        clock.setInSight(true)
        await window.settle()
        #expect(counts.currentOnly == initial + 1)
        #expect(counts.shownLine == 6)
        #expect(counts.shownPosition == 21_000)
    }

    private struct BreakView: View {
        let coordinator: SungLineState
        let counts: ViewCounts
        var body: some View {
            let _ = (counts.breakOnly += 1)
            Text(coordinator.instrumentalBreak == nil ? "n" : "b")
        }
    }

    private struct BothView: View {
        let coordinator: SungLineState
        let counts: ViewCounts
        var body: some View {
            let _ = (counts.both += 1)
            Text("\(coordinator.current.lowerBound):\(coordinator.instrumentalBreak?.nextIndex ?? -1)")
        }
    }

    @Test func swiftUIViewsInvalidateOnlyForObservedLineFields() async {
        reset()
        defer { reset() }

        let counts = ViewCounts()
        let window = await HostedWindow(size: CGSize(width: 200, height: 120)) {
            UnrelatedView(coordinator: coordinator, counts: counts)
        }
        defer { window.close() }

        let base = (counts.unrelated, counts.currentOnly, counts.breakOnly, counts.both)
        let pause = InstrumentalBreak(nextIndex: 3, start: 8, end: 13)
        let steps: [(Range<Int>, InstrumentalBreak?)] = [
            (0..<1, nil),
            (1..<2, nil),
            (2..<2, pause),
            (2..<2, pause),
            (3..<4, nil),
            (3..<4, nil),
            (4..<5, nil),
        ]
        for (current, instrumentalBreak) in steps {
            coordinator.update(current: current, instrumentalBreak: instrumentalBreak)
            await window.settle(.milliseconds(30))
        }

        #expect(counts.unrelated - base.0 == 0)
        #expect(counts.currentOnly - base.1 == 5)
        #expect(counts.breakOnly - base.2 == 2)
        #expect(counts.both - base.3 == 5)
    }

    private struct PlayerView: View {
        let coordinator: SungLineState
        let counts: ViewCounts
        var body: some View {
            let _ = (counts.unrelated += 1)
            BuiltApart {
                let _ = (counts.shownLine = coordinator.current.lowerBound)
                Text("\(coordinator.current.lowerBound)")
            }
        }
    }

    /// The lyrics are built inside the player, which has much else that no line changes.
    @Test func aLineLeavesWhatIsAroundTheLyricsAsItIs() async {
        reset()
        defer { reset() }
        let counts = ViewCounts()
        let window = await HostedWindow(size: CGSize(width: 200, height: 120)) {
            PlayerView(coordinator: coordinator, counts: counts)
        }
        defer { window.close() }
        let built = counts.unrelated
        for line in 1...3 {
            coordinator.update(current: line..<(line + 1), instrumentalBreak: nil)
            await window.settle(.milliseconds(30))
        }
        await window.settle()
        #expect(counts.shownLine == 3)
        #expect(counts.unrelated == built)
    }
    #endif
}
