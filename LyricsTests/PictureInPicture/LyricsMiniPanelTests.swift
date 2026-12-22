#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Lyrics

/// The floating lyrics panel's size belongs to the person resizing it. Its SwiftUI content used
/// to be able to resize it from inside a window layout, which on a tall window turned into a
/// loop AppKit ended with an exception that crashed the app.
@MainActor
@Suite("Mac floating lyrics panel", .serialized)
struct LyricsMiniPanelTests {
    private let start = CGRect(x: 120, y: 120, width: 420, height: 180)

    /// Lets AppKit run a few display cycles, so any layout-driven resize would have happened.
    private func settle() async {
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func panel(showing rootView: some View) -> LyricsMiniPanel {
        let panel = LyricsMiniPanel.make(contentRect: start, rootView: rootView)
        panel.orderFrontRegardless()
        return panel
    }

    @Test func hostingViewIsNotTheContentView() throws {
        let panel = panel(showing: Color.black)
        defer { panel.orderOut(nil) }
        let content = try #require(panel.contentView)
        #expect(!(content.className.contains("NSHostingView")))
        let hosting = try #require(content.subviews.first)
        #expect(hosting.className.contains("NSHostingView"))
        #expect(hosting.frame == content.bounds)
        #expect(hosting.autoresizingMask == [.width, .height])
    }

    /// Content that wants more room than the window has no say in the window's size. With the
    /// hosting view as the content view, SwiftUI grew this window to fit the content.
    @Test func contentCannotResizeTheWindow() async {
        let panel = panel(showing: Color.red.frame(minWidth: 600, minHeight: 300))
        defer { panel.orderOut(nil) }
        await settle()
        #expect(panel.frame == start)
    }

    @Test func contentCannotShrinkTheWindow() async {
        let panel = panel(showing: Color.red.frame(maxWidth: 300, maxHeight: 140))
        defer { panel.orderOut(nil) }
        panel.setFrame(CGRect(x: 120, y: 120, width: 500, height: 600), display: true)
        await settle()
        #expect(panel.frame.size == CGSize(width: 500, height: 600))
    }

    private func visibleFrame(of panel: NSPanel) -> CGRect {
        (panel.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
    }

    /// The crash: a 500×1001 window. Resizing to tall sizes, near the top of the screen and
    /// animated, keeps every size it's given and the content follows.
    ///
    /// AppKit keeps the panel within the visible frame, and a Dock that hides itself takes some
    /// of that while it's popped up. If that happened during a step, the step is done again.
    @Test func tallResizesKeepTheirSize() async throws {
        let controller = LyricsMiniWindowController()
        let panel = panel(showing: LyricsMiniWindowView(controller: controller))
        defer { panel.orderOut(nil) }
        for (index, height) in [1001, 640, 1001, 300, 1001].enumerated() {
            var size = CGSize.zero
            for _ in 0..<5 {
                let visible = visibleFrame(of: panel)
                size = CGSize(width: 500, height: min(CGFloat(height), visible.height))
                let frame = CGRect(x: visible.maxX - size.width, y: visible.maxY - size.height, width: size.width, height: size.height)
                panel.setFrame(frame, display: true, animate: index.isMultiple(of: 2))
                await settle()
                if visibleFrame(of: panel) == visible { break }
            }
            #expect(panel.frame.size == size)
            let hosting = try #require(panel.contentView?.subviews.first)
            #expect(hosting.frame.size == size)
        }
    }
}
#endif
