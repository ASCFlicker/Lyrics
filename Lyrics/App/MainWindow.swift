#if os(macOS)
import AppKit

/// The Mac app's own window, as opposed to the floating lyrics. Those are a panel, and the app
/// counts as visible while they're all that can be seen of it.
@MainActor
enum MainWindow {
    /// Whether any of it can be seen: it's open, and not covered, minimized or behind the lock
    /// screen.
    static var isInSight: Bool { isInSight(among: NSApp.windows) }

    static func isInSight(among windows: [NSWindow]) -> Bool {
        windows.contains { !($0 is NSPanel) && $0.canBecomeMain && $0.isVisible && $0.occlusionState.contains(.visible) }
    }
}
#endif
