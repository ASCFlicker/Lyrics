import QuartzCore
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
struct ProgressLayerBarTests {
    private let clock = PlaybackClock()

    private func makeView(
        width: CGFloat = 320, durationMs: Int = 100_000, isMirrored: Bool = false
    ) -> ProgressLayerView {
        let bar = ProgressLayerBar(clock: clock, durationMs: durationMs, hasHandle: true)
        let view = ProgressLayerView(bar: bar)
        view.frame = CGRect(x: 0, y: 0, width: width, height: 24)
        view.show(bar, isMirrored: isMirrored, scale: 2)
        return view
    }

    /// Where the played part ends.
    private func end(of view: ProgressLayerView) -> CGFloat { view.fill.frame.maxX }

    #if os(macOS)
    /// Down, and as soft as the one SwiftUI gives a circle.
    @Test func theHandlesShadowIsSwiftUIs() async throws {
        let window = await HostedWindow(size: CGSize(width: 320, height: 100)) {
            VStack {
                Circle().fill(.white).frame(width: 12, height: 12).shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                ProgressLayerBar(clock: clock, durationMs: 100_000, hasHandle: true).frame(height: 24)
            }
        }
        defer { window.close() }
        func all(in layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(all) }
        let view = try #require(window.views(ProgressLayerView.self).first)
        let root = try #require(window.views(NSView.self).first?.layer)
        let circle = try #require(all(in: root).first { $0.shadowOpacity > 0 && $0 !== view.handle })
        #expect(circle.contentsAreFlipped() == view.handle.contentsAreFlipped() && circle.shadowOffset == view.handle.shadowOffset)
        #expect(circle.shadowRadius == view.handle.shadowRadius)
        let strength = Float(circle.shadowColor?.alpha ?? 0) * circle.shadowOpacity
        #expect(abs(strength - view.handle.shadowOpacity) < 0.001)
    }
    #endif

    @Test func onlyStepsOfAPhysicalPixelGlide() {
        func glide(_ old: Double, _ new: Double, width: CGFloat, scale: CGFloat, isScrubbing: Bool = false) -> TimeInterval? {
            ProgressLayerView.glide(from: old, to: new, width: width, scale: scale, isScrubbing: isScrubbing)
        }
        #expect(glide(0.25, 0.251, width: 320, scale: 3) == nil)
        #expect(glide(0.25, 0.251, width: 500, scale: 1) == nil)
        #expect(glide(0.25, 0.2511, width: 500, scale: 2) == 0.2)
        #expect(glide(0.9, 0.5, width: 320, scale: 2) == 0.2)
        #expect(glide(0.1, 0.5, width: 320, scale: 2, isScrubbing: true) == nil)
    }

    @Test func theLayersFollowTheClockWithoutAnotherUpdate() {
        let view = makeView()
        clock.update(25_000)
        #expect(end(of: view) == 80)
        #expect(view.handle.position.x == 80)
        let glide = view.fill.animation(forKey: "position.x")
        #expect(glide?.duration == 0.2)
        // A seek back, and a position past the end of the song.
        clock.update(10_000)
        #expect(end(of: view) == 32)
        clock.update(200_000)
        #expect(end(of: view) == 320)
        #expect(view.handle.position.x == 314)
    }

    @Test func ticksUnderAPixelAddUpWithoutGliding() {
        let view = makeView()
        clock.update(25_000)
        view.fill.removeAllAnimations()
        for ms in stride(from: 25_060, through: 26_020, by: 60) { clock.update(ms) }
        #expect(end(of: view) == 83.5)
        #expect(view.handle.position.x == 83.5)
        #expect(view.fill.animationKeys() == nil)
        // A longer step after them still does.
        clock.update(27_000)
        #expect(view.fill.animation(forKey: "position.x")?.duration == 0.2)
    }

    @Test func hiddenTicksAreCaughtUpWithAtOnce() {
        let view = makeView()
        clock.setInSight(false)
        clock.update(25_000)
        clock.update(50_000)
        #expect(end(of: view) == 0)
        clock.setInSight(true)
        #expect(end(of: view) == 160)
    }

    @Test func rightToLeftItFillsFromTheRight() {
        clock.update(25_000)
        let view = makeView(isMirrored: true)
        #expect(view.fill.frame.minX == 240)
        #expect(view.handle.position.x == 240)
    }

    @Test func theFingerIsFollowedAtOnceAndNotTheClock() {
        clock.update(25_000)
        let view = makeView()
        func drag(_ fraction: Double?) {
            view.show(
                ProgressLayerBar(clock: clock, durationMs: 100_000, scrubFraction: fraction, hasHandle: true),
                isMirrored: false, scale: 2
            )
        }
        drag(0.5)
        #expect(end(of: view) == 160)
        #expect(view.track.bounds.height == 11)
        #expect(view.handle.bounds.width == 20)
        drag(0.75)
        #expect(end(of: view) == 240)
        #expect(view.fill.animation(forKey: "position.x") == nil)
        clock.update(26_000)
        #expect(end(of: view) == 240)
        drag(nil)
        #expect(end(of: view) == 83)
        #expect(view.track.bounds.height == 6)
    }

    @Test func aNewWidthOrSongMovesIt() {
        clock.update(25_000)
        let view = makeView()
        view.frame.size.width = 640
        view.show(ProgressLayerBar(clock: clock, durationMs: 100_000, hasHandle: true), isMirrored: false, scale: 2)
        #expect(end(of: view) == 160)
        view.show(ProgressLayerBar(clock: clock, durationMs: 50_000, hasHandle: true), isMirrored: false, scale: 2)
        #expect(end(of: view) == 320)
        view.show(ProgressLayerBar(clock: clock, durationMs: 0, hasHandle: true), isMirrored: false, scale: 2)
        #expect(end(of: view) == 0)
    }

    @Test func theTimesCountWholeSecondsEachWay() {
        // The time left turns over at another moment than the time played.
        #expect(PlaybackSeconds(ms: 1_000, durationMs: 60_500) == PlaybackSeconds(ms: 1_400, durationMs: 60_500))
        #expect(PlaybackSeconds(ms: 1_400, durationMs: 60_500) != PlaybackSeconds(ms: 1_600, durationMs: 60_500))
        #expect(PlaybackSeconds(ms: 1_600, durationMs: 60_500).left == 58)
        #expect(PlaybackSeconds(ms: 70_000, durationMs: 60_500).left == 0)
    }
}
