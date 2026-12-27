import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Volume throttle")
struct ThrottleTests {
    final class Sent { var values: [Int] = [] }

    @Test func firstValueGoesAtOnceThenTheLatestPerInterval() async throws {
        let sent = Sent()
        let throttle = Throttle<Int>(interval: .milliseconds(100)) { sent.values.append($0) }

        throttle.send(10)
        throttle.send(20)
        throttle.send(30)
        #expect(sent.values == [10])

        // As long as it takes: on a busy Mac the timer can run late.
        let deadline = ContinuousClock.now + .seconds(10)
        while sent.values.count < 2, .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sent.values == [10, 30])
    }

    @Test func flushSendsWhatIsWaiting() {
        let sent = Sent()
        let throttle = Throttle<Int>(interval: .seconds(10)) { sent.values.append($0) }

        throttle.send(1)
        throttle.send(2)
        throttle.flush()
        #expect(sent.values == [1, 2])

        // After a flush, the next value goes straight away again.
        throttle.send(3)
        #expect(sent.values == [1, 2, 3])
    }

    @Test func flushWithNothingWaitingSendsNothing() {
        let sent = Sent()
        let throttle = Throttle<Int>(interval: .seconds(10)) { sent.values.append($0) }

        throttle.send(5)
        throttle.flush()
        #expect(sent.values == [5])
    }
}
