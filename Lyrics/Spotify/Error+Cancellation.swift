import Foundation

extension Error {
    /// The task waiting for this was cancelled, so nobody needs the answer: Swift's
    /// `CancellationError`, or the `URLError(.cancelled)` that URLSession throws instead when
    /// the task running a request is cancelled (a page closing, a `.task(id:)` restarting).
    /// Neither is a failure to show.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}
