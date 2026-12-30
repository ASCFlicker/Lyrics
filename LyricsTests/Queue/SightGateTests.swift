import Combine
import Testing
@testable import Lyrics

/// The position is always true, but only announced while the app's own window can be seen.
@MainActor
@Suite("Announcing playback out of sight")
struct SightGateTests {
    private final class Count {
        var changes = 0
        var subscription: AnyCancellable?

        init(_ publisher: ObservableObjectPublisher) {
            subscription = publisher.sink { [weak self] in self?.changes += 1 }
        }
    }

    @Test func everyTickIsAnnouncedInSight() {
        let clock = PlaybackClock()
        let count = Count(clock.objectWillChange)
        for tick in 1...5 { clock.progressMs = tick * 200 }
        #expect(count.changes == 5)
    }

    @Test func hiddenTicksStayReadableAndComeBackAsOneChange() {
        let clock = PlaybackClock()
        let count = Count(clock.objectWillChange)
        clock.sight.setInSight(false)
        for tick in 1...5 {
            clock.progressMs = tick * 200
            // What the floating lyrics read.
            #expect(clock.progressMs == tick * 200)
        }
        #expect(count.changes == 0)

        // Paused by now, so no later tick would announce it.
        clock.sight.setInSight(true)
        #expect(count.changes == 1)
        clock.sight.setInSight(true)
        #expect(count.changes == 1)
        clock.progressMs = 1200
        #expect(count.changes == 2)
    }

    @Test func comingBackWithNothingMissedAnnouncesNothing() {
        let clock = PlaybackClock()
        let count = Count(clock.objectWillChange)
        clock.sight.setInSight(false)
        clock.sight.setInSight(true)
        #expect(count.changes == 0)
    }

    @Test func aBreakEndingIsAnnouncedOutOfSight() {
        let publisher = ObservableObjectPublisher()
        let gate = SightGate(publisher)
        let count = Count(publisher)
        gate.setInSight(false)
        gate.willChange()
        #expect(count.changes == 0)
        gate.willChange(evenUnseen: true)
        #expect(count.changes == 1)
        // That redraw showed the missed change too.
        gate.setInSight(true)
        #expect(count.changes == 1)
    }
}
