#if os(macOS)
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("Scroll glide")
struct ScrollGlideTests {
    @Test func springFollowsTheScrollItStandsInFor() throws {
        let spring = Spring(response: 0.6, dampingRatio: 0.9)
        let animation = try #require(ScrollGlide.animation(from: -180, spring: spring) as? CASpringAnimation)
        #expect(animation.isAdditive)
        #expect(animation.keyPath == "bounds.origin.y")
        #expect(animation.fromValue as? CGFloat == -180)
        #expect(animation.toValue as? Int == 0)
        #expect(animation.stiffness == spring.stiffness && animation.damping == spring.damping && animation.mass == spring.mass)
        // It ends with less than a pixel to go, and not long after the eye has it there.
        let left = 180 - spring.value(target: 180.0, time: animation.duration)
        #expect(abs(left) < 0.34)
        #expect(animation.duration < 1)
    }

    private func scroller() -> (NSWindow, NSScrollView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroller = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        scroller.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 3000))
        window.contentView?.wantsLayer = true
        window.contentView?.addSubview(scroller)
        // Which gives the clip view's layer its place among the others.
        window.displayIfNeeded()
        CATransaction.flush()
        return (window, scroller)
    }

    private func glides(_ scroller: NSScrollView) -> Int { scroller.contentView.layer?.animationKeys()?.count ?? 0 }

    @Test func onlyTheJumpGlides() throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide(), spring = Spring(response: 0.6, dampingRatio: 0.9)
        glide.attach(to: scroller)
        try #require(glide.isReady)
        let clip = scroller.contentView

        clip.setBoundsOrigin(CGPoint(x: 0, y: 40))
        #expect(glides(scroller) == 0)

        glide.jump(by: 120, spring) {
            // The last step of a scroll that the jump cuts short.
            clip.setBoundsOrigin(CGPoint(x: 0, y: 42))
            #expect(glides(scroller) == 0)
            clip.setBoundsOrigin(CGPoint(x: 0, y: 160))
        }
        #expect(clip.bounds.origin.y == 160)
        #expect(glides(scroller) == 1)

        // Whatever comes next is no jump.
        clip.setBoundsOrigin(CGPoint(x: 0, y: 300))
        #expect(glides(scroller) == 1)
    }

    /// Where the list ends, it has less far to go than the line would.
    @Test func aJumpThatTheListCutsShortStillGlides() throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide(), spring = Spring(response: 0.6, dampingRatio: 0.9), clip = scroller.contentView
        glide.attach(to: scroller)
        clip.setBoundsOrigin(CGPoint(x: 0, y: 2690))
        glide.jump(by: 120, spring) { clip.setBoundsOrigin(CGPoint(x: 0, y: 2700)) }
        #expect(glides(scroller) == 1)
        // There already, it doesn't wait for another.
        glide.jump(by: 120, spring) {}
        clip.setBoundsOrigin(CGPoint(x: 0, y: 2600))
        #expect(glides(scroller) == 1)
    }

    @Test func aFingerCallsTheJumpOff() {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide()
        glide.attach(to: scroller)
        glide.jump(by: 120, Spring(response: 0.6, dampingRatio: 0.9)) {}
        glide.settle()
        scroller.contentView.setBoundsOrigin(CGPoint(x: 0, y: 120))
        #expect(glides(scroller) == 0)
    }

    @Test func aLateScrollIsNoJump() async throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide()
        glide.attach(to: scroller)
        glide.jump(by: 120, Spring(response: 0.6, dampingRatio: 0.9)) {}
        try await Task.sleep(for: .milliseconds(400))
        scroller.contentView.setBoundsOrigin(CGPoint(x: 0, y: 120))
        #expect(glides(scroller) == 0)
    }

    @Test func withoutAScrollViewItIsNotReady() {
        let glide = ScrollGlide()
        #expect(!glide.isReady)
        let (window, scroller) = scroller()
        defer { window.close() }
        glide.attach(to: scroller)
        #expect(glide.isReady)
        glide.attach(to: nil)
        #expect(!glide.isReady)
    }

    /// The window may go away without the anchor detaching first. AppKit keeps a local event
    /// monitor until it's explicitly removed, and Swift doesn't run didSet in deinit.
    @Test func droppingAnAttachedGlideRemovesItsClickMonitor() throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        weak var monitor: AnyObject?
        try autoreleasepool {
            let glide = ScrollGlide()
            glide.attach(to: scroller)
            monitor = try #require(glide.clicks as AnyObject?)
        }
        #expect(monitor == nil)
    }

    /// Halfway there, the list is where it's seen as soon as a hand is on it.
    @Test func itStaysWhereItIsSeenUnderAHand() async throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide(), spring = Spring(response: 0.6, dampingRatio: 0.9), clip = scroller.contentView
        glide.attach(to: scroller)
        glide.jump(by: 120, spring) { clip.setBoundsOrigin(CGPoint(x: 0, y: 120)) }
        CATransaction.flush()
        let seen = 120 + glide.remaining
        #expect(seen < 100)
        glide.settle()
        #expect(glides(scroller) == 0)
        #expect(abs(glide.remaining) < 0.5)
        #expect(clip.bounds.origin.y > seen - 1 && clip.bounds.origin.y < 100)
    }

    @Test func aNewSongIsThereAtOnce() {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide(), clip = scroller.contentView
        glide.attach(to: scroller)
        glide.jump(by: 120, Spring(response: 0.6, dampingRatio: 0.9)) { clip.setBoundsOrigin(CGPoint(x: 0, y: 120)) }
        glide.stop()
        #expect(glides(scroller) == 0)
        #expect(clip.bounds.origin.y == 120)
    }

    /// A click, or a menu, is for the line that's seen there. The list goes on after it.
    @Test(arguments: [false, true])
    func aClickOnTheWayFindsWhatIsSeen(isHeld: Bool) async throws {
        let glide = ScrollGlide()
        var clicked: [Int] = []
        let window = await HostedWindow(size: CGSize(width: 200, height: 300)) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<40, id: \.self) { index in
                        Color.red.frame(height: 50).contentShape(.rect).onTapGesture { clicked.append(index) }
                    }
                }
                .background { ScrollGlideAnchor(glide: glide) }
            }
        }
        defer { window.close() }
        try #require(glide.isReady)
        let clip = try #require(glide.clip), top = clip.bounds.origin.y
        glide.jump(by: 200, Spring(response: 600, dampingRatio: 1)) { clip.setBoundsOrigin(CGPoint(x: 0, y: top + 200)) }
        CATransaction.flush()
        try #require(glide.remaining < -190)
        await window.click(CGPoint(x: 100, y: 125), isHeld: isHeld) {
            glide.letClickThrough()
            #expect(abs(clip.bounds.origin.y - top) < 10)
        }
        #expect(clicked == [2])
        #expect(abs(clip.bounds.origin.y - top - 200) < 0.01)
        #expect(glide.remaining < -100)
    }

    /// The list doesn't stop for a click, or start over.
    @Test func aClickDoesNotSlowTheList() async throws {
        let (window, scroller) = scroller()
        defer { window.close() }
        let glide = ScrollGlide(), clip = scroller.contentView
        glide.attach(to: scroller)
        glide.jump(by: 200, Spring(response: 60, dampingRatio: 1)) { clip.setBoundsOrigin(CGPoint(x: 0, y: 200)) }
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(50))
        let key = try #require(clip.layer?.animationKeys()?.first)
        let began = try #require(clip.layer?.animation(forKey: key)?.beginTime)
        try #require(began > 0)
        glide.letClickThrough()
        #expect(glides(scroller) == 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(clip.bounds.origin.y == 200)
        #expect(clip.layer?.animation(forKey: key)?.beginTime == began)
    }

    /// Whatever has the list go elsewhere in that moment has the last word.
    @Test func aClickDoesNotBringBackAnEarlierMove() async throws {
        let spring = Spring(response: 600, dampingRatio: 1)
        for next in 0..<4 {
            let (window, scroller) = scroller()
            defer { window.close() }
            let glide = ScrollGlide(), clip = scroller.contentView
            glide.attach(to: scroller)
            glide.jump(by: 200, spring) { clip.setBoundsOrigin(CGPoint(x: 0, y: 200)) }
            CATransaction.flush()
            glide.letClickThrough()
            #expect(clip.bounds.origin.y < 10)
            switch next {
            case 0: glide.stop(); clip.setBoundsOrigin(.zero)
            case 1: glide.jump(by: 90, spring) { clip.setBoundsOrigin(CGPoint(x: 0, y: 90)) }
            case 2: clip.setBoundsOrigin(CGPoint(x: 0, y: 700))
            default: glide.attach(to: nil)
            }
            let y = clip.bounds.origin.y
            try await Task.sleep(for: .milliseconds(30))
            #expect(clip.bounds.origin.y == y)
            #expect(glides(scroller) == (next == 1 ? 1 : 0))
        }
    }
}
#endif
