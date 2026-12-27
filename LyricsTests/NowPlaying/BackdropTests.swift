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

    @Test func theDotsHoldStillWhileThePlayerIsDown() {
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: true))
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: true, isInBreak: true))
        // Outside a break the lyrics know the song is playing, so they still go back to the
        // sung line after being scrolled.
        #expect(InstrumentalDotsPause.lyricsPlay(isPlaying: true, isShowing: false, isInBreak: false))
        #expect(!InstrumentalDotsPause.lyricsPlay(isPlaying: false, isShowing: true, isInBreak: true))
    }
}
