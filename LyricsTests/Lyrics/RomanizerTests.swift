import Foundation
import NaturalLanguage
import Testing
@testable import Lyrics

/// The lyrics in these tests are made up.
private func lyrics(_ texts: [String]) -> [LyricLine] {
    texts.enumerated().map { LyricLine(id: $0, time: TimeInterval($0 * 4), text: $1) }
}

@Suite("Language of each line")
struct LineLanguageTests {
    private static let hooks = [
        "Oh-oh-oh-oh, oh-oh-oh",
        "La la la, la la la la",
        "Na na na, hey, na na na",
        "Bang bang bang, bang bang bang",
        "Doo doo doo, da da da",
    ]
    private static let verses: [(NLLanguage, [String])] = [
        (.english, ["I left the porch light burning", "You were walking down the road", "Tell me when the summer ends", "I will wait for you at home"]),
        (.spanish, ["La luna sale tarde", "Te espero junto al mar", "No quiero dormir sin ti", "Dime cuando vuelves"]),
        (.french, ["Je marche sous la pluie", "La ville dort encore", "Tu m'attends sur le quai", "Dis-moi quand tu reviens"]),
        (.german, ["Ich warte auf den Regen", "Die Straße ist so leer", "Du kommst nicht mehr nach Haus", "Sag mir wann der Sommer endet"]),
        (.italian, ["Cammino sotto la pioggia", "Il treno parte alle sei", "Non dimenticare il mio nome", "Dimmi quando torni"]),
    ]

    /// The language every line got, or nil when they differ or have none.
    private func onlyLanguage(of lines: [LyricLine]) -> NLLanguage? {
        let languages = Romanizer.lineLanguages(of: lines)
        guard languages.count == lines.count, Set(languages.values).count == 1 else { return nil }
        return languages.values.first
    }

    /// Read as one text, these came out as Romanian, Polish, Indonesian and so on.
    @Test(arguments: hooks)
    func aRepeatedHookDoesNotDecideTheLanguage(hook: String) {
        for (language, verse) in Self.verses {
            let lines = lyrics(Array(repeating: hook, count: 12) + verse)
            #expect(onlyLanguage(of: lines) == language, "\(hook) with a verse in \(language.rawValue)")
        }
    }

    @Test(arguments: [
        (NLLanguage.english, ["Come here", "One more time", "Turn it up"]),
        (.spanish, ["Ven aquí", "Otra vez", "Te quiero"]),
        (.french, ["Viens ici", "Encore une fois", "Je t'aime"]),
        (.german, ["Komm zu mir", "Noch einmal", "Ich liebe dich"]),
    ])
    func shortLyricsKeepTheirLanguage(language: NLLanguage, texts: [String]) {
        #expect(onlyLanguage(of: lyrics(texts)) == language)
    }

    @Test func aKoreanSongsEnglishLinesAreEnglish() {
        let lines = lyrics(
            ["비가 내리는 밤", "너를 기다려", "Turn it up now", "Baby come back home"]
                + Array(repeating: "Bang bang bang", count: 8)
        )
        let languages = Romanizer.lineLanguages(of: lines)
        #expect(languages[0] == .korean)
        #expect(languages[1] == .korean)
        #expect((2..<lines.count).allSatisfy { languages[$0] == .english })
        #expect(Romanizer.mainLanguage(of: lines, languages: languages) == .korean)
        // Only the Korean lines are romanized.
        #expect(Set(Romanizer.romanize(lines, languages: languages).keys) == [0, 1])
    }

    @Test(arguments: [
        (NLLanguage.japanese, ["雨が降る夜に", "君を待っている", "東京"]),
        (.traditionalChinese, ["我們走在雨裡", "城市的燈火閃爍"]),
        (.simplifiedChinese, ["我们走在雨里", "城市的灯火闪烁"]),
        (.korean, ["비가 내리는 밤", "너를 기다려"]),
        (.russian, ["Я иду под дождём", "Город ещё спит"]),
        (.greek, ["Περπατώ στη βροχή", "Η πόλη κοιμάται ακόμα"]),
    ])
    func otherScriptsKeepTheirLanguageAndRomanization(language: NLLanguage, texts: [String]) {
        // With a Latin hook, which has a language of its own.
        let lines = lyrics(texts + Array(repeating: "La la la", count: 6))
        let languages = Romanizer.lineLanguages(of: lines)
        #expect(texts.indices.allSatisfy { languages[$0] == language })
        #expect(Set(Romanizer.romanize(lines, languages: languages).keys) == Set(texts.indices))
    }

    @Test func readingMatchesTheTwoStepsItTakesOffTheMainActor() async {
        let lines = lyrics(["雨が降る夜に", "Turn it up now", "待って"])
        let reading = await Romanizer.reading(of: lines)
        let languages = Romanizer.lineLanguages(of: lines)
        #expect(reading.languages == languages)
        #expect(reading.romanized == Romanizer.romanize(lines, languages: languages))
        #expect(reading.romanized[2] == "matte")
    }

    /// "Instrumental" by itself reads as German, so a track without words was offered for translation.
    @Test func theInstrumentalLabelHasNoLanguage() async {
        let languages = Romanizer.lineLanguages(of: [.instrumental])
        #expect(languages.isEmpty)
        #expect(Romanizer.mainLanguage(of: [.instrumental], languages: languages) == nil)
        #expect(LyricsTranslation.groups(in: [.instrumental], languages: languages).isEmpty)
        #expect(await LyricsTranslation.models(from: Set(languages.values)) == nil)
    }

    @Test func aFewCreditsDoNotMakeAnEnglishSongNonLatin() {
        let verse = Array(repeating: "I left the porch light burning", count: 30)
        #expect(!Romanizer.isInNonLatinScript(lyrics(verse)))
        #expect(!Romanizer.isInNonLatinScript(lyrics(["作词 : 某人", "作曲 : 某人"] + verse)))
        // English hooks and all, a Korean song is still in Hangul.
        #expect(Romanizer.isInNonLatinScript(lyrics(Array(repeating: "너를 기다려", count: 6) + verse)))
        #expect(!Romanizer.isInNonLatinScript([]))
    }
}

@Suite("Romaji made on device")
struct RomajiTests {
    private func romaji(_ text: String) -> String? {
        Romanizer.romanize([LyricLine(id: 0, time: 0, text: text)], languages: [0: .japanese])[0]
    }

    @Test(arguments: [
        ("待って", "matte"),
        ("言った", "itta"),
        ("行っちゃった", "itchatta"),
        ("思ってる", "omotteru"),
        ("引っ張って", "hippatte"),
        ("言っていい", "itte ii"),
        ("待ってぇ", "mattee"),
        ("すーっと", "sūtto"),
        // Words the tokenizer keeps whole were right already.
        ("ずっと", "zutto"),
        ("真っ赤", "makka"),
    ])
    func smallTsuDoublesTheNextConsonant(text: String, expected: String) {
        #expect(romaji(text) == expected)
    }

    @Test(arguments: [
        // A space, punctuation or a new word between them keeps the consonant single.
        ("あっ 今日も", "a kyou mo"),
        ("あっ今日も", "a kyou mo"),
        ("行っ てる", "i teru"),
        // At the end of a line, and before a vowel.
        ("はぁっ", "haa"),
        ("好きっ", "suki"),
        ("やっえ", "ya e"),
    ])
    func smallTsuIsSilentOtherwise(text: String, expected: String) {
        #expect(romaji(text) == expected)
    }

    @Test(arguments: [
        ("ヴァイオリン", "vaiorin"),
        ("ヴェール", "vēru"),
        ("ウィスキー", "wisukī"),
        ("スウィート", "suwīto"),
        ("ハロウィン", "harowin"),
        ("トゥナイト", "tunaito"),
        ("タトゥー", "tatū"),
        ("デュエット", "dyuetto"),
        ("フュージョン", "fyūjon"),
        ("モーツァルト", "mōtsaruto"),
        ("スィート", "sīto"),
        ("クィーン", "kwīn"),
        ("イェイ", "yei"),
    ])
    func smallVowelsReplaceTheOneBefore(text: String, expected: String) {
        #expect(romaji(text) == expected)
    }

    @Test(arguments: [
        ("さぁ", "saa"),
        ("ねぇ", "nee"),
        ("あぁ", "aa"),
        ("なぁに", "naani"),
        ("ふぅ", "fuu"),
        ("うっせぇ", "ussee"),
        ("きゃぁぁ", "kyaaa"),
    ])
    func smallVowelsDrawOutTheSameOne(text: String, expected: String) {
        #expect(romaji(text) == expected)
    }

    @Test func aTildeInTheLyricsStays() {
        #expect(romaji("待って～")?.hasPrefix("matte ") == true)
        #expect(romaji("待って～")?.contains("~") == true)
        #expect(romaji("ねぇ～ あの")?.hasPrefix("nee ") == true)
    }

    @Test func particlesKeepTheirReading() {
        #expect(romaji("君は待っている") == "kimi wa matte iru")
    }
}
