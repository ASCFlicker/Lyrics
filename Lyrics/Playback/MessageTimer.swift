import Accessibility
import Foundation

/// Times how long a short message stays up, and has VoiceOver read it out, since it goes before
/// it could be found. Counted rather than matched by its text, so the same message shown again
/// gets its full time instead of going when the first one's is up.
@MainActor
final class MessageTimer {
    private let duration: Duration
    private let announce: @MainActor (String) -> Void
    private var count = 0

    init(
        _ duration: Duration = .seconds(4),
        announce: @escaping @MainActor (String) -> Void = MessageTimer.speak
    ) {
        self.duration = duration
        self.announce = announce
    }

    /// `message` was just shown: runs `clear` once it has been up long enough, unless another
    /// was shown meanwhile. `longer` is for one with something to press.
    func shown(_ message: String, longer: Duration = .zero, clear: @escaping @MainActor () -> Void) {
        announce(message)
        count += 1
        let shown = count
        Task {
            try? await Task.sleep(for: duration + longer)
            if count == shown { clear() }
        }
    }

    /// High priority, so VoiceOver naming the button just pressed doesn't cut it off.
    static func speak(_ message: String) {
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }
}
