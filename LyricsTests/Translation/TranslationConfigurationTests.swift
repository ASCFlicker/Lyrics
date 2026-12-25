import Foundation
import NaturalLanguage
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

    @Test func identicalWordsFromDifferentLanguagesStayIndependent() {
        let groups = [
            LyricsTranslation.SourceGroup(language: .german, source: Locale.Language(identifier: "de"),
                                          lines: [LyricLine(id: 0, time: 1, text: "Gift")]),
            LyricsTranslation.SourceGroup(language: .english, source: Locale.Language(identifier: "en"),
                                          lines: [LyricLine(id: 1, time: 2, text: "Gift")])
        ]
        let result = LyricsTranslation.lyrics(for: groups, waiting: [.english], trackID: "song",
                                              from: [.german: [LyricsTranslation.key("Gift"): "poison"]])
        #expect(result.lines == [0: "poison"])
        #expect(result.pending == [1])
    }

    @Test func requestDetectsSameCountLyricChanges() {
        let first = LyricsTranslationModifier.Request(
            trackID: "t1",
            lines: [LyricLine(id: 0, time: 1, text: "你好"), LyricLine(id: 1, time: 2, text: "世界")],
            languages: [0: .simplifiedChinese, 1: .simplifiedChinese],
            model: .fast
        )
        let changed = LyricsTranslationModifier.Request(
            trackID: "t1",
            lines: [LyricLine(id: 0, time: 1, text: "こんにちは"), LyricLine(id: 1, time: 2, text: "世界")],
            languages: [0: .simplifiedChinese, 1: .simplifiedChinese],
            model: .fast
        )
        #expect(first != changed)
    }
}
