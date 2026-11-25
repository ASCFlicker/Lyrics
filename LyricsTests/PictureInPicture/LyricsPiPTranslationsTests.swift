import Testing
@testable import Lyrics

@Suite("Floating lyrics translations")
struct LyricsPiPTranslationsTests {
    let saved = [0: "uno", 1: "dos"]

    @Test func nothingWhileTranslationIsOff() {
        let live = TranslatedLyrics(trackID: "t1", lines: [0: "uno"])
        #expect(LyricsPiPTranslations.shown(enabled: false, trackID: "t1", live: live, saved: saved).isEmpty)
    }

    @Test func nothingWithoutASong() {
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: nil, live: TranslatedLyrics(), saved: saved).isEmpty)
    }

    @Test func savedTranslationsShowWithoutNowPlaying() {
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: TranslatedLyrics(), saved: saved) == saved)
    }

    @Test func nowPlayingsTranslationsWinForTheirSong() {
        let live = TranslatedLyrics(trackID: "t1", lines: [1: "two (live)", 2: "tres"])
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved) == [0: "uno", 1: "two (live)", 2: "tres"])
    }

    @Test func anotherSongsLiveTranslationsAreIgnored() {
        // Now Playing last showed the previous song (the main window closed since, say).
        let live = TranslatedLyrics(trackID: "previous", lines: [0: "wrong", 5: "wrong"])
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved) == saved)
    }
}
