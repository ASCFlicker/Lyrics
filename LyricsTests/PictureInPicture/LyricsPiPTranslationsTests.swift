import Foundation
import NaturalLanguage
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

    @Test func liveOnlyLinesStillRequireTheExactInput() {
        let request = LyricsPiPTranslations.Request(
            trackID: "t1", lines: [LyricLine(id: 0, time: 1, text: "un")], languages: [0: .french], preferred: .fast
        )
        var live = TranslatedLyrics(trackID: "t1", lines: [0: "one"], input: request)
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: [:]).isEmpty)
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: [:], request: request) == live.lines)
        live.lines = [:]
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved, request: request) == saved)
    }

    @Test func anotherSongsLiveTranslationsAreIgnored() {
        // Now Playing last showed the previous song (the main window closed since, say).
        let live = TranslatedLyrics(trackID: "previous", lines: [0: "wrong", 5: "wrong"])
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved) == saved)
    }

    @Test func translatesHereUnlessNowPlayingShowsAndTranslatesTheSong() {
        #expect(LyricsPiPTranslations.leavesTranslatingToNowPlaying(isVisible: true, liveTrackID: "t1", trackID: "t1"))
        // The main window closed, so Now Playing's last song doesn't count.
        #expect(!LyricsPiPTranslations.leavesTranslatingToNowPlaying(isVisible: false, liveTrackID: "t1", trackID: "t1"))
        #expect(!LyricsPiPTranslations.leavesTranslatingToNowPlaying(isVisible: true, liveTrackID: "previous", trackID: "t1"))
    }

    @Test func nowPlayingClosesOnlyWhenTheLastViewGoes() {
        var presence = NowPlayingPresence()
        // `#expect` can't call a mutating method, so each answer is kept first.
        let firstAppears = presence.update(visible: true)
        // Another window, or iPad's new view before the old one goes.
        let secondAppears = presence.update(visible: true)
        let oneGoes = presence.update(visible: false)
        #expect(!firstAppears && !secondAppears && !oneGoes)
        #expect(presence.isVisible)

        let lastGoes = presence.update(visible: false)
        #expect(lastGoes)
        #expect(!presence.isVisible)

        // An extra disappearance doesn't go below zero.
        let extraGoes = presence.update(visible: false)
        #expect(!extraGoes)
        #expect(presence.count == 0)
        let comesBack = presence.update(visible: true)
        #expect(!comesBack)
        #expect(presence.isVisible)
    }

    @Test func savedTranslationsCountIdentityEntriesAsComplete() async {
        let language: NLLanguage = LyricsTranslation.target.languageCode == .japanese ? .french : .japanese
        let source = Locale.Language(identifier: language.rawValue)
        let lines = [
            LyricLine(id: 0, time: 1, text: "OK"),
            LyricLine(id: 1, time: 2, text: "你好")
        ]
        let languages = [0: language, 1: language]
        let key = LyricsTranslation.cacheKey(source: source, model: .fast)

        let complete = await LyricsTranslation.saved(lines: lines, trackID: "complete", languages: languages, model: .fast) { _, requestedKey in
            #expect(requestedKey == key)
            return ["OK": "OK", "你好": "Hello"]
        }
        #expect(complete.lines == [1: "Hello"])
        #expect(complete.isComplete)

        let incomplete = await LyricsTranslation.saved(lines: lines, trackID: "incomplete", languages: languages, model: .fast) { _, _ in
            ["OK": "OK"]
        }
        #expect(incomplete.lines.isEmpty)
        #expect(!incomplete.isComplete)
    }

    @Test func savedTranslationsStayScopedToEachLanguageGroup() async {
        let candidates: [NLLanguage] = [.japanese, .simplifiedChinese, .french, .spanish].filter {
            Locale.Language(identifier: $0.rawValue).languageCode != LyricsTranslation.target.languageCode
        }
        let firstLanguage = candidates[0]
        let secondLanguage = candidates[1]
        let secondKey = LyricsTranslation.cacheKey(source: Locale.Language(identifier: secondLanguage.rawValue), model: .fast)
        let lines = [
            LyricLine(id: 0, time: 1, text: "OK"),
            LyricLine(id: 1, time: 2, text: "OK")
        ]
        let languages = [0: firstLanguage, 1: secondLanguage]

        let result = await LyricsTranslation.saved(lines: lines, trackID: "mixed", languages: languages, model: .fast) { _, key in
            key == secondKey ? ["OK": "Okay"] : [:]
        }
        #expect(result.lines == [1: "Okay"])
        #expect(!result.isComplete)
    }

    @Test func requestDetectsSameCountLyricAndLanguageChanges() {
        let first = LyricsPiPTranslations.Request(
            trackID: "t1",
            lines: [LyricLine(id: 0, time: 1, text: "你好"), LyricLine(id: 1, time: 2, text: "世界")],
            languages: [0: .simplifiedChinese, 1: .simplifiedChinese],
            preferred: .fast
        )
        let changedText = LyricsPiPTranslations.Request(
            trackID: "t1",
            lines: [LyricLine(id: 0, time: 1, text: "こんにちは"), LyricLine(id: 1, time: 2, text: "世界")],
            languages: [0: .simplifiedChinese, 1: .simplifiedChinese],
            preferred: .fast
        )
        let changedLanguage = LyricsPiPTranslations.Request(
            trackID: "t1",
            lines: [LyricLine(id: 0, time: 1, text: "你好"), LyricLine(id: 1, time: 2, text: "世界")],
            languages: [0: .japanese, 1: .simplifiedChinese],
            preferred: .fast
        )
        #expect(first != changedText)
        #expect(first != changedLanguage)
        let live = TranslatedLyrics(trackID: "t1", lines: [0: "live"], input: first)
        let changedModel = LyricsPiPTranslations.Request(
            trackID: "t1", lines: first.lines, languages: first.languages, preferred: .appleIntelligence
        )
        for request in [changedText, changedLanguage, changedModel] {
            #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved, request: request) == saved)
        }
        #expect(LyricsPiPTranslations.shown(enabled: true, trackID: "t1", live: live, saved: saved, request: first)[0] == "live")
    }
}
