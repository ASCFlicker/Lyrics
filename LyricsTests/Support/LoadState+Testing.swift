@testable import Lyrics

extension LoadState {
    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    /// The message shown for a failure, or `nil` when it didn't fail.
    var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}
