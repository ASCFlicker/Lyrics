import Foundation
#if os(macOS)
import AppKit
#endif
import QuartzCore
import SwiftUI
import Testing
@testable import Lyrics

/// White titles and lyrics over the cover's colors, which are dark enough for them whatever the cover.
@Suite("Now Playing's backdrop")
struct BackdropTests {
    @Test(arguments: [SIMD3(1.0, 1.0, 1.0), SIMD3(1.0, 1.0, 0.0), SIMD3(0.0, 1.0, 1.0), SIMD3(0.8, 0.8, 0.8)])
    func whiteTextReadsOverBrightCovers(cover: SIMD3<Double>) throws {
        let pixels = [SIMD3<Double>](repeating: cover, count: 32 * 32)
        let wash = try #require(CoverWash(pixels, ink: CoverInk.measure(pixels)))
        for shade in wash.shades {
            let light = 0.2126 * ArtworkBrightness.linear(shade.red)
                + 0.7152 * ArtworkBrightness.linear(shade.green)
                + 0.0722 * ArtworkBrightness.linear(shade.blue)
            #expect(1.05 / (light + 0.05) >= 4.5)
        }
    }

    @Test func increaseContrastBrightensDimmedText() {
        #expect(BackdropShade.textOpacity(0.65, increasedContrast: false) == 0.65)
        #expect(BackdropShade.textOpacity(0.65, increasedContrast: true) == 0.85)
        #expect(BackdropShade.textOpacity(0.9, increasedContrast: true) == 0.9)
    }

    // MARK: Out of sight

    @Test func theMeshHoldsStillWhileThePlayerIsDown() {
        #expect(!MeshBackdrop.isPaused(reduceMotion: false, isShowing: true))
        #expect(MeshBackdrop.isPaused(reduceMotion: false, isShowing: false))
        #expect(MeshBackdrop.isPaused(reduceMotion: true, isShowing: true))
        #expect(!MeshBackdrop.isPaused(reduceMotion: false, isShowing: true, isWindowInSight: true))
        #expect(MeshBackdrop.isPaused(reduceMotion: false, isShowing: true, isWindowInSight: false))
    }

    #if os(macOS)
    private final class StubWindow: NSWindow {
        var isOpen = true
        var isSeen = true
        override var isVisible: Bool { isOpen }
        override var canBecomeMain: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
    }

    private final class StubPanel: NSPanel {
        override var isVisible: Bool { true }
        override var canBecomeMain: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    @MainActor
    private static func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            OperationQueue.main.addOperation {
                continuation.resume()
            }
        }
    }

    @MainActor
    @Test func macMeshTracksMainWindowVisibilityThroughNotifications() async {
        let center = NotificationCenter()
        let window = StubWindow()
        window.isReleasedWhenClosed = false
        let panel = StubPanel()
        panel.isReleasedWhenClosed = false
        var checks = 0

        // Launch before the window is visible, then show it before onAppear runs.
        window.isOpen = false
        let visibility = MeshBackdrop.WindowVisibility(center: center) {
            checks += 1
            return MainWindow.isInSight(among: [panel, window])
        }
        #expect(!visibility.isInSight)
        #expect(MeshBackdrop.isPaused(reduceMotion: false, isShowing: true, isWindowInSight: visibility.isInSight))
        #expect(checks == 1)

        window.isOpen = true
        visibility.start()
        #expect(visibility.isInSight)
        #expect(!MeshBackdrop.isPaused(reduceMotion: false, isShowing: true, isWindowInSight: visibility.isInSight))
        #expect(checks == 2)

        // Covered while the floating panel remains visible.
        window.isSeen = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        await Self.drainMainQueue()
        #expect(!visibility.isInSight)
        #expect(MeshBackdrop.isPaused(reduceMotion: false, isShowing: true, isWindowInSight: visibility.isInSight))
        #expect(checks == 3)

        // Uncovered again.
        window.isSeen = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        await Self.drainMainQueue()
        #expect(visibility.isInSight)
        #expect(checks == 4)

        // Minimized and restored.
        window.isOpen = false
        center.post(name: NSWindow.didMiniaturizeNotification, object: window)
        await Self.drainMainQueue()
        #expect(!visibility.isInSight)
        #expect(checks == 5)

        window.isOpen = true
        center.post(name: NSWindow.didDeminiaturizeNotification, object: window)
        await Self.drainMainQueue()
        #expect(visibility.isInSight)
        #expect(checks == 6)

        // Stopped view unregisters observers and does not react to later notifications.
        visibility.stop()
        window.isSeen = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        await Self.drainMainQueue()
        #expect(visibility.isInSight)
        #expect(checks == 6)

        // Restarting refreshes missed notifications immediately.
        visibility.start()
        #expect(!visibility.isInSight)
        #expect(checks == 7)
        visibility.stop()
    }
    #endif

    // MARK: Drift

    /// Drawing less often must not turn the drift into visible steps.
    @Test func theMeshMovesInSmallSteps() {
        let step = MeshBackdrop.frameInterval
        // Both waves come back together after 2π / 0.01 seconds.
        for time in stride(from: 0, to: 2 * Double.pi / 0.01, by: 0.5) {
            for (from, to) in zip(MeshBackdrop.points(at: time), MeshBackdrop.points(at: time + step)) {
                #expect(max(abs(to.x - from.x), abs(to.y - from.y)) < 0.003)
            }
        }
    }

    @Test func theMeshKeepsItsPath() {
        let time = 12.5
        let a = Float(sin(time * 0.35)) * 0.12
        let b = Float(cos(time * 0.27)) * 0.12
        let expected: [SIMD2<Float>] = [
            [0, 0], [0.5 + b, 0], [1, 0],
            [0, 0.5 + a], [0.5 + b, 0.5 - a], [1, 0.5 - b],
            [0, 1], [0.5 - a, 1], [1, 1]
        ]
        #expect(MeshBackdrop.points(at: time) == expected)
    }

    /// The render server fades between exact snapshots, placed at the times they were drawn for.
    @MainActor @Test func theMeshFadesBetweenSnapshotsOnTime() throws {
        let drift = MeshDrift(layer: CALayer())
        drift.update(colors: MeshBackdrop.night, isRunning: true)
        #expect(drift.layer.contents == nil, "Nothing draws before the view is on screen")

        func fade(at time: TimeInterval) throws -> CAKeyframeAnimation {
            drift.advance(at: time, mediaTime: 1000 + time)
            return try #require(drift.layer.animation(forKey: "drift") as? CAKeyframeAnimation)
        }
        let first = try fade(at: 12.25)
        #expect(abs(first.beginTime - 1012) < 0.001)
        #expect(first.calculationMode == .linear)
        #expect(first.duration == 3 * MeshDrift.interval)
        #expect(first.preferredFrameRateRange.preferred == Float(1 / MeshBackdrop.frameInterval))

        // The next one starts from snapshots the last one already had, and draws only one.
        let second = try fade(at: 13.25)
        #expect(abs(second.beginTime - 1013) < 0.001)
        let old = try #require(first.values), new = try #require(second.values)
        #expect(new.count == 4)
        for (a, b) in zip(old.dropFirst(), new) { #expect(a as AnyObject === b as AnyObject) }
    }

    @MainActor @Test func aPausedMeshHoldsOneSnapshot() {
        let drift = MeshDrift(layer: CALayer())
        drift.update(colors: MeshBackdrop.night, isRunning: true)
        drift.isOnScreen = true
        #expect(drift.layer.animation(forKey: "drift") != nil)
        #expect(drift.isTicking)
        drift.update(colors: MeshBackdrop.night, isRunning: false)
        #expect(drift.layer.contents != nil)
        #expect(drift.layer.animation(forKey: "drift") == nil)
        #expect(!drift.isTicking)
        drift.update(colors: MeshBackdrop.night, isRunning: true)
        #expect(drift.isTicking)
        drift.isOnScreen = false
        #expect(!drift.isTicking)
    }

    @Test func theDotsHoldStillWhileThePlayerIsDown() {
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: true))
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: true, isInBreak: true))
        // Outside a break the lyrics know the song is playing, so they still go back to the
        // sung line after being scrolled.
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: false))
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: false, isShowing: true, isInBreak: true))
    }
}
