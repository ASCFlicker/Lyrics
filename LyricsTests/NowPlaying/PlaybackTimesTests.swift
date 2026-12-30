#if os(macOS)
import QuartzCore
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("The times under the progress bar")
struct PlaybackTimesTests {
    private let clock = PlaybackClock()

    private static let look = PlaybackTimesView.Look(
        font: CTFontCreateUIFontForLanguage(.system, 10, nil)!, opacity: 0.6, isMirrored: false, scale: 2
    )

    private func makeView(durationMs: Int = 60_500, look: PlaybackTimesView.Look = look) -> PlaybackTimesView {
        let view = PlaybackTimesView()
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 3)
        view.show(clock, durationMs: durationMs, look: look)
        return view
    }

    @Test func theyFollowTheClockWithoutAnotherUpdate() {
        let view = makeView()
        #expect(view.played.text == "0:00")
        #expect(view.left.text == "-1:00")
        clock.update(1_400)
        #expect(view.played.text == "0:01")
        #expect(view.left.text == "-0:59")
        // The time left turns over at another moment than the time played.
        clock.update(1_600)
        #expect(view.played.text == "0:01")
        #expect(view.left.text == "-0:58")
        clock.update(70_000)
        #expect(view.left.text == "-0:00")
    }

    @Test func hiddenTicksAreCaughtUpWithAtOnce() {
        let view = makeView()
        clock.setInSight(false)
        clock.update(30_000)
        #expect(view.played.text == "0:00")
        clock.setInSight(true)
        #expect(view.played.text == "0:30")
    }

    @Test func anotherSongOrClockChangesThem() {
        clock.update(5_000)
        let view = makeView()
        view.show(clock, durationMs: 3_725_000, look: Self.look)
        #expect(view.left.text == "-1:02:00")
        let other = PlaybackClock()
        other.update(9_000)
        view.show(other, durationMs: 60_500, look: Self.look)
        #expect(view.played.text == "0:09")
        clock.update(20_000)
        #expect(view.played.text == "0:09")
    }

    @Test func theyKeepToTheirEnds() {
        clock.update(5_000)
        let view = makeView()
        #expect(view.played.frame.minX == 0)
        #expect(view.left.frame.maxX == 300)
        view.frame.size.width = 200
        view.show(clock, durationMs: 60_500, look: Self.look)
        #expect(view.left.frame.maxX == 200)
        var mirrored = Self.look
        mirrored.isMirrored = true
        view.show(clock, durationMs: 60_500, look: mirrored)
        #expect(view.played.frame.maxX == 200)
        #expect(view.left.frame.minX == 0)
    }

    /// What SwiftUI makes of the same row of text.
    private struct Reference: View {
        let seconds: PlaybackSeconds
        let opacity: Double

        var body: some View {
            HStack {
                Text(verbatim: seconds.playedText)
                Spacer()
                Text(verbatim: seconds.leftText)
            }
            .font(PlaybackTimes.font)
            .foregroundStyle(.white.opacity(opacity))
        }
    }

    private func pixels(_ content: some View, direction: LayoutDirection, weight: LegibilityWeight) async throws -> Data {
        let size = CGSize(width: 260, height: 30)
        let hosting = NSHostingView(
            rootView: content.frame(width: size.width, height: size.height)
                .environment(\.layoutDirection, direction).environment(\.legibilityWeight, weight)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let layer = try #require(hosting.layer)
        if layer.isGeometryFlipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        return try #require(context.makeImage()?.dataProvider?.data) as Data
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft], [LegibilityWeight.regular, .bold])
    func theyLookLikeSwiftUIsText(direction: LayoutDirection, weight: LegibilityWeight) async throws {
        for (ms, durationMs) in [(71_300, 213_500), (754_000, 7_325_000)] {
            clock.update(ms)
            let times = PlaybackTimes(clock: clock, durationMs: durationMs, scrubbedMs: nil, scrubStartMs: 0, opacity: 0.6)
            let reference = Reference(seconds: PlaybackSeconds(ms: ms, durationMs: durationMs), opacity: 0.6)
            let drawn = try await pixels(times, direction: direction, weight: weight)
            let expected = try await pixels(reference, direction: direction, weight: weight)
            #expect(drawn == expected)
            #expect(expected.contains { $0 != 0 })
        }
    }

    @Test func swiftUIDrawsThemUnderAFinger() async {
        clock.update(20_000)
        let window = await HostedWindow(size: CGSize(width: 300, height: 60)) {
            PlaybackProgressView(clock: clock, trackID: "a", durationMs: 100_000, isPlaying: true, onSeek: { clock.update($0) })
        }
        defer { window.close() }
        #expect(window.views(PlaybackTimesView.self).count == 1)
        await window.drag(from: CGPoint(x: 60, y: 20), by: CGSize(width: 90, height: 0))
        // Back once the fade has had its time.
        for _ in 0..<40 where window.views(PlaybackTimesView.self).isEmpty { await window.settle(.milliseconds(50)) }
        #expect(window.views(PlaybackTimesView.self).first?.played.text == "0:50")
    }

    @Test func voiceOverReadsTheClock() async throws {
        clock.update(71_300)
        let window = await HostedWindow(size: CGSize(width: 300, height: 60), readsAccessibility: true) {
            PlaybackProgressView(clock: clock, trackID: "a", durationMs: 213_500, isPlaying: true, onSeek: { clock.update($0) })
        }
        defer { window.close() }
        func position() -> HostedWindow.Element? { window.elements.first { $0.label == "Playback position" } }
        let first = try #require(position(), "\(window.elements)")
        #expect(first.value == "1:11 of 3:33")
        // The bar and the times, down to the foot of the text.
        #expect(first.frame.height == 41)
        #expect(window.elements.count == 1)
        clock.update(99_100)
        await window.settle()
        #expect(position()?.value == "1:39 of 3:33")
    }
}
#endif
