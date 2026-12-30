import Foundation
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
    }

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

    @Test func theDotsHoldStillWhileThePlayerIsDown() {
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: true))
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: true, isInBreak: true))
        // Outside a break the lyrics know the song is playing, so they still go back to the
        // sung line after being scrolled.
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: false))
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: false, isShowing: true, isInBreak: true))
    }
}
