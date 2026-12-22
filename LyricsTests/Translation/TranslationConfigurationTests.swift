import Foundation
import Testing
import Translation
@testable import Lyrics

/// `translationTask` only runs for a configuration unlike the last one it ran, so each song's
/// must differ from the one before, even in the same language.
@Suite("Translation session configurations")
struct TranslationConfigurationTests {
    let chinese = Locale.Language(identifier: "zh-Hant")
    let french = Locale.Language(identifier: "fr")

    @Test func firstConfigurationIsPlain() {
        let first = LyricsTranslation.configuration(source: chinese, model: .fast, after: nil)
        #expect(first == LyricsTranslation.configuration(source: chinese, model: .fast))
    }

    @Test func sameLanguageAgainIsANewConfiguration() {
        let first = LyricsTranslation.configuration(source: chinese, model: .fast, after: nil)
        let second = LyricsTranslation.configuration(source: chinese, model: .fast, after: first)
        let third = LyricsTranslation.configuration(source: chinese, model: .fast, after: second)
        #expect(second != first)
        #expect(third != second)
        #expect(third != first)
        #expect(second.source == chinese)
        #expect(LyricsTranslation.sameSession(first, third))
    }

    @Test func anotherLanguageIsItsOwn() {
        let first = LyricsTranslation.configuration(source: chinese, model: .fast, after: nil)
        let next = LyricsTranslation.configuration(source: french, model: .fast, after: first)
        #expect(next == LyricsTranslation.configuration(source: french, model: .fast))
        #expect(!LyricsTranslation.sameSession(first, next))
    }

    @Test func anotherModelIsItsOwn() {
        guard #available(iOS 26.4, macOS 26.4, *) else { return }
        let first = LyricsTranslation.configuration(source: chinese, model: .fast, after: nil)
        let next = LyricsTranslation.configuration(source: chinese, model: .appleIntelligence, after: first)
        #expect(next == LyricsTranslation.configuration(source: chinese, model: .appleIntelligence))
    }

    /// A download that was declined isn't asked for with every song.
    @Test func aLanguageThatIsntOnTheDeviceIsLeftOutFromThenOn() {
        #expect(LyricsTranslation.recovery(isInstalled: false, restarts: 0) == .skipFromNowOn)
    }

    /// Whatever stopped it, the language works, so later songs still try it.
    @Test func aLanguageOnTheDeviceIsTriedAgain() {
        #expect(LyricsTranslation.recovery(isInstalled: true, restarts: 0) == .tryAgain)
        #expect(LyricsTranslation.recovery(isInstalled: true, restarts: LyricsTranslation.maxRestarts - 1) == .tryAgain)
        #expect(LyricsTranslation.recovery(isInstalled: true, restarts: LyricsTranslation.maxRestarts) == .skipForSong)
    }
}
