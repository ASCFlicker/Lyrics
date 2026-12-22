#if os(macOS)
import AppKit
import Testing
@testable import Lyrics

/// The device picker opens on the app's own window, so the floating lyrics being in sight
/// doesn't count.
@MainActor
@Suite("Mac main window in sight")
struct MainWindowTests {
    private final class Window: NSWindow {
        var isOpen = true
        var isSeen = true
        override var isVisible: Bool { isOpen }
        override var canBecomeMain: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
    }

    private final class Panel: NSPanel {
        override var isVisible: Bool { true }
        override var canBecomeMain: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    @Test func onlyTheAppsOwnWindowCounts() {
        let window = Window()
        window.isReleasedWhenClosed = false
        let panel = Panel()
        panel.isReleasedWhenClosed = false
        #expect(MainWindow.isInSight(among: [panel, window]))

        // Behind another app's window, with the floating lyrics on top.
        window.isSeen = false
        #expect(!MainWindow.isInSight(among: [panel, window]))

        // Closed, or not open yet.
        window.isSeen = true
        window.isOpen = false
        #expect(!MainWindow.isInSight(among: [panel, window]))
        #expect(!MainWindow.isInSight(among: [panel]))
    }
}
#endif
