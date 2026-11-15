import Foundation

/// Passes values on at most once per `interval`: the first at once, then the latest one at the
/// end of each interval while more keep coming. For the volume slider, so a drag sends a few
/// requests rather than one per frame, and still ends on the value it was let go at.
@MainActor
final class Throttle<Value> {
    private let interval: Duration
    private let action: @MainActor (Value) -> Void
    private var waiting: Value?
    private var timer: Task<Void, Never>?

    init(interval: Duration, action: @escaping @MainActor (Value) -> Void) {
        self.interval = interval
        self.action = action
    }

    func send(_ value: Value) {
        if timer == nil {
            action(value)
            startTimer()
        } else {
            waiting = value
        }
    }

    /// Sends a value still waiting now, as when a drag ends.
    func flush() {
        timer?.cancel()
        timer = nil
        if let value = waiting {
            waiting = nil
            action(value)
        }
    }

    private func startTimer() {
        timer = Task { [weak self, interval] in
            try? await Task.sleep(for: interval)
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            if let value = self.waiting {
                self.waiting = nil
                self.action(value)
                self.startTimer()
            }
        }
    }
}
