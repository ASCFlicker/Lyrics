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
        for tick in 1...5 { clock.update(tick * 200) }
        #expect(count.changes == 5)
    }

    @Test func hiddenTicksStayReadableAndComeBackAsOneChange() {
        let clock = PlaybackClock()
        let count = Count(clock.objectWillChange)
        clock.setInSight(false)
        for tick in 1...5 {
            clock.update(tick * 200)
            // What the floating lyrics read.
            #expect(clock.progressMs == tick * 200)
        }
        #expect(count.changes == 0)

        // Paused by now, so no later tick would announce it.
        clock.setInSight(true)
        #expect(count.changes == 1)
        clock.setInSight(true)
        #expect(count.changes == 1)
        clock.update(1200)
        #expect(count.changes == 2)
    }

    @Test func comingBackWithNothingMissedAnnouncesNothing() {
        let clock = PlaybackClock()
        let count = Count(clock.objectWillChange)
        clock.setInSight(false)
        clock.setInSight(true)
        #expect(count.changes == 0)
    }

}
