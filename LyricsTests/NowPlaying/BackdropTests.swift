import CoreGraphics
import Testing
@testable import Lyrics

/// White titles and lyrics over the blurred album art: bright covers get a darker shade.
@Suite("Now Playing's backdrop")
struct BackdropTests {
    /// The contrast of white text over a gray cover this bright under a shade this dark.
    private func contrast(brightness: Double, shade: Double) -> Double {
        let gray = ArtworkBrightness.gray(luminance: brightness) * (1 - shade)
        return 1.05 / (ArtworkBrightness.linear(gray) + 0.05)
    }

    @Test(arguments: [1.0, 0.8, 0.6, 0.4])
    func whiteTextReadsOverBrightCovers(brightness: Double) {
        let shade = BackdropShade.over(brightness: brightness, increasedContrast: false)
        #expect(contrast(brightness: brightness, shade: shade.top) >= 4.49)
        #expect(contrast(brightness: brightness, shade: shade.bottom) >= 4.49)
        // The usual shade alone fell short at the header.
        #expect(contrast(brightness: brightness, shade: BackdropShade.usual.top) < 4.49)
    }

    @Test(arguments: [0.0, 0.05, 0.15, 0.3])
    func darkCoversKeepTheUsualShade(brightness: Double) {
        #expect(BackdropShade.over(brightness: brightness, increasedContrast: false) == .usual)
    }

    @Test func noArtKeepsTheUsualShade() {
        #expect(BackdropShade.usual == BackdropShade(top: 0.25, bottom: 0.55))
        #expect(BackdropShade.over(brightness: nil, increasedContrast: false) == .usual)
        #expect(BackdropShade.over(brightness: nil, increasedContrast: true) == .usual)
    }

    @Test(arguments: [1.0, 0.5, 0.3])
    func increaseContrastDarkensBrightCoversFurther(brightness: Double) {
        let usual = BackdropShade.over(brightness: brightness, increasedContrast: false)
        let increased = BackdropShade.over(brightness: brightness, increasedContrast: true)
        #expect(increased.top > usual.top)
        #expect(contrast(brightness: brightness, shade: increased.top) >= 6.99)
        // A dark cover is well past that already.
        #expect(BackdropShade.over(brightness: 0.05, increasedContrast: true) == .usual)
    }

    @Test func increaseContrastBrightensDimmedText() {
        #expect(BackdropShade.textOpacity(0.65, increasedContrast: false) == 0.65)
        #expect(BackdropShade.textOpacity(0.65, increasedContrast: true) == 0.85)
        #expect(BackdropShade.textOpacity(0.9, increasedContrast: true) == 0.9)
    }

    private func fill(_ context: CGContext, _ gray: CGFloat, _ rect: CGRect) {
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(rect)
    }

    private func brightness(_ draw: (CGContext, CGFloat) -> Void) throws -> Double {
        let cover = try #require(Cover.make { context, side in
            fill(context, 0, CGRect(x: 0, y: 0, width: side, height: side))
            draw(context, CGFloat(side))
        })
        return try #require(ArtworkBrightness.measure(cover))
    }

    @Test func plainCoversMeasureAsTheirColor() throws {
        let black = try brightness { _, _ in }
        #expect(black < 0.001)
        let white = try brightness { context, side in fill(context, 1, CGRect(x: 0, y: 0, width: side, height: side)) }
        #expect(white > 0.99)
        let yellow = try brightness { context, side in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        #expect(abs(yellow - 0.9278) < 0.01)
    }

    /// Half black, half white: the average is a middling gray, but the white half can be the
    /// one behind the title.
    @Test func aHalfWhiteCoverCountsAsWhite() throws {
        let half = try brightness { context, side in fill(context, 1, CGRect(x: 0, y: 0, width: side, height: side / 2)) }
        #expect(half > 0.99)
        #expect(BackdropShade.over(brightness: half, increasedContrast: false).top > 0.5)
    }

    /// Thin white lettering blurs away into the dark cover around it.
    @Test func aDarkCoverWithALittleWhiteStaysDark() throws {
        let lettering = try brightness { context, side in
            for line in stride(from: 40, to: side, by: 80) {
                fill(context, 1, CGRect(x: 0, y: line, width: side, height: 4))
            }
        }
        #expect(lettering < 0.02)
        #expect(BackdropShade.over(brightness: lettering, increasedContrast: false) == .usual)
    }

    @Test func theBrightPartIsTheBrightestQuarter() {
        #expect(ArtworkBrightness.brightPart(of: [0, 0.1, 0, 0.8, 0, 0, 0.6, 0]) == 0.7)
        #expect(ArtworkBrightness.brightPart(of: [0.4]) == 0.4)
        #expect(ArtworkBrightness.brightPart(of: []) == 0)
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
