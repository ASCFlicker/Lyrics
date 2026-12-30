import Foundation
import NaturalLanguage

/// On-device romanization: pinyin for Chinese, romaji for Japanese, Revised Romanization for
/// Korean, BGN for Russian/Ukrainian, and ASCII transliteration for other non-Latin scripts.
/// Each line is read in its own language, so a Korean song's Chinese verse gets pinyin.
enum Romanizer {
    typealias Reading = (languages: [Int: NLLanguage], romanized: [Int: String])

    /// One completed on-device reading, handed off to playback only after it fetches its own lyrics.
    @MainActor
    final class ReadingPrefetch {
        private var next: (trackID: String, lines: [LyricLine], reading: Reading)?

        func prepare(for trackID: String, lines: [LyricLine]) async -> Reading? {
            guard !Task.isCancelled else { return nil }
            let reading = await Romanizer.reading(of: lines)
            guard !Task.isCancelled else { return nil }
            next = (trackID, lines, reading)
            return reading
        }

        func clear() {
            next = nil
        }

        func take(for trackID: String, lines: [LyricLine]) -> Reading? {
            guard let next, next.trackID == trackID else { return nil }
            self.next = nil
            // String equality treats composed Hangul and its decomposed form as equal,
            // but the romanizer reads individual scalars. Check the original bytes too.
            guard next.lines.elementsEqual(lines, by: {
                $0 == $1 && $0.text.utf8.elementsEqual($1.text.utf8)
            }) else { return nil }
            return next.reading
        }

        func reading(for trackID: String, lines: [LyricLine]) async -> Reading {
            if let reading = take(for: trackID, lines: lines) { return reading }
            return await Romanizer.reading(of: lines)
        }
    }

    /// Language of each line, keyed by line id. Lines are grouped by script and each group is
    /// judged as a whole, since a short line alone is easy to misjudge. Lines without letters,
    /// and lines whose language can't be told, are left out.
    static func lineLanguages(of lines: [LyricLine]) -> [Int: NLLanguage] {
        // The app's own label for a track without words, which on its own reads as German.
        guard lines != [.instrumental] else { return [:] }

        var groups: [Script: [LyricLine]] = [:]
        for line in lines {
            if let group = script(of: line.text) {
                groups[group, default: []].append(line)
            }
        }

        var languages: [Int: NLLanguage] = [:]
        func assign(_ language: NLLanguage?, to group: Script) {
            guard let language else { return }
            for line in groups[group] ?? [] {
                languages[line.id] = language
            }
        }

        assign(.korean, to: .korean)
        assign(.japanese, to: .japanese)
        if let han = groups[.han] {
            // Kanji-only lines in a Japanese song are Japanese, which the kana lines around them show.
            // Without any kana it's a Chinese song.
            let kana = groups[.japanese] ?? []
            if !kana.isEmpty,
               recognize(kana + han, among: [.japanese, .simplifiedChinese, .traditionalChinese]) == .japanese {
                assign(.japanese, to: .han)
            } else {
                assign(recognize(han, among: [.simplifiedChinese, .traditionalChinese]), to: .han)
            }
        }
        for group in [Script.cyrillic, .other] {
            if let groupLines = groups[group] {
                assign(recognize(groupLines), to: group)
            }
        }
        if let latin = groups[.latin] {
            assign(recognizeLineByLine(latin), to: .latin)
        }
        return languages
    }

    /// `lineLanguages(of:)` and the romanization that goes with it, worked out off the main
    /// actor: a long song takes long enough (around 100 ms) to hold up the screen.
    static func reading(of lines: [LyricLine]) async -> Reading {
        await Task.detached(priority: .userInitiated) {
            let languages = lineLanguages(of: lines)
            return (languages, romanize(lines, languages: languages))
        }.value
    }

    /// Romanized text keyed by line id, each line read in its own language from `languages`.
    /// Lines already in Latin script are left out, so the result is empty for English (and
    /// similar) songs.
    static func romanize(_ lines: [LyricLine], languages: [Int: NLLanguage]) -> [Int: String] {
        var result: [Int: String] = [:]
        var seen: [RomanizeKey: String?] = [:]
        for index in lines.indices {
            let line = lines[index]
            guard containsNonLatinLetters(line.text) else { continue }
            let key = RomanizeKey(text: line.text, language: languages[line.id])
            if !seen.isEmpty, let cached = seen[key] {
                if let cached {
                    result[line.id] = cached
                }
                continue
            }
            let latin = romanize(line.text, language: key.language)
            let value = !latin.isEmpty && latin != line.text ? latin : nil
            if index + 1 < lines.endIndex {
                if seen.isEmpty {
                    seen.reserveCapacity(lines.endIndex - index)
                }
                seen[key] = .some(value)
            }
            if let value {
                result[line.id] = value
            }
        }
        return result
    }

    /// Keyed by raw UTF-8 bytes so canonically equivalent forms (such as composed vs. decomposed
    /// Hangul) never collide, paired with the line's assigned language.
    private struct RomanizeKey: Hashable {
        let text: String
        let language: NLLanguage?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.language == rhs.language && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(language)
            var copy = text
            copy.withUTF8 { buffer in
                hasher.combine(buffer.count)
                hasher.combine(bytes: UnsafeRawBufferPointer(buffer))
            }
        }
    }

    /// Whether lyrics are written in a script other than Latin, English hooks and all. One line in
    /// ten has to be: fewer can be credits, which some copies of English songs have in Chinese.
    static func isInNonLatinScript(_ lines: [LyricLine]) -> Bool {
        let count = lines.filter { containsNonLatinLetters($0.text) }.count
        return count > 0 && count * 10 >= lines.count
    }

    /// The language a song is mostly in: the most common one among its non-Latin lines (so a
    /// K-pop song with English hooks is Korean), else among all its lines. A tie goes to the
    /// language whose first line comes earliest.
    static func mainLanguage(of lines: [LyricLine], languages: [Int: NLLanguage]) -> NLLanguage? {
        let nonLatin = lines.filter { containsNonLatinLetters($0.text) && languages[$0.id] != nil }
        let counted = nonLatin.isEmpty ? lines : nonLatin
        var counts: [NLLanguage: Int] = [:]
        var firstHeard: [NLLanguage] = []
        for line in counted {
            guard let language = languages[line.id] else { continue }
            if counts[language] == nil {
                firstHeard.append(language)
            }
            counts[language, default: 0] += 1
        }

        var best: (language: NLLanguage, count: Int)?
        for language in firstHeard {
            let count = counts[language, default: 0]
            if count > (best?.count ?? 0) {
                best = (language, count)
            }
        }
        return best?.language
    }

    /// Menu label for the romanization system used for `language`.
    static func name(for language: NLLanguage?) -> String {
        switch language {
        case .simplifiedChinese?, .traditionalChinese?: return "Pinyin"
        case .japanese?: return "Romaji"
        default: return "Romanization"
        }
    }

    /// True when two romanizations of the same lines mostly agree once tone marks are ignored.
    /// For Chinese this tells Mandarin pinyin apart from Cantonese readings.
    static func readingsAgree(_ a: [Int: String], _ b: [Int: String]) -> Bool {
        var same = 0
        var total = 0
        for (id, lhs) in a {
            guard let rhs = b[id] else { continue }
            let left = syllables(lhs)
            let right = syllables(rhs)
            total += max(left.count, right.count)
            same += zip(left, right).filter { $0 == $1 }.count
        }
        return total > 0 && Double(same) / Double(total) >= 0.6
    }

    private static func syllables(_ text: String) -> [Substring] {
        (text.applyingTransform(.stripDiacritics, reverse: false) ?? text)
            .lowercased()
            .split { !$0.isLetter }
    }

    // MARK: Languages

    /// The script that decides how a line's language is told.
    private enum Script {
        case korean, japanese, han, cyrillic, other, latin
    }

    /// Checked in this order because Japanese mixes kana with kanji, and Korean sometimes has
    /// hanja; `nil` for a line without letters.
    private static func script(of text: String) -> Script? {
        let scalars = text.unicodeScalars
        if scalars.contains(where: { hangulSyllable($0) != nil }) { return .korean }
        if scalars.contains(where: isKana) { return .japanese }
        if scalars.contains(where: isHan) { return .han }
        if scalars.contains(where: isCyrillic) { return .cyrillic }
        if containsNonLatinLetters(text) { return .other }
        if scalars.contains(where: { $0.properties.isAlphabetic }) { return .latin }
        return nil
    }

    /// The language of `lines` taken together, limited to `candidates` when given; `nil` when it
    /// can't be told.
    private static func recognize(_ lines: [LyricLine], among candidates: [NLLanguage] = []) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        if !candidates.isEmpty {
            recognizer.languageConstraints = candidates
        }
        recognizer.processString(lines.map(\.text).joined(separator: "\n"))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language
    }

    /// The language most of `lines` are in when each is read by itself; `nil` when it can't be
    /// told. For Latin script, which most languages share: read as one text, a hook's repeated
    /// "oh-oh-oh" or "la la la" outweighs the real words, and an English song comes out Hungarian
    /// or Polish. Here a repeated line counts once, and a line counts for as many different words
    /// as it has.
    private static func recognizeLineByLine(_ lines: [LyricLine]) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        var scores: [NLLanguage: Double] = [:]
        var seen: Set<String> = []
        for line in lines where seen.insert(line.text).inserted {
            let words = Set(line.text.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" })
            recognizer.reset()
            recognizer.processString(line.text)
            for (language, probability) in recognizer.languageHypotheses(withMaximum: 5) where language != .undetermined {
                scores[language, default: 0] += probability * Double(words.count)
            }
        }
        return scores.max { $0.value < $1.value }?.key
    }

    // MARK: Transforms

    private static func romanize(_ text: String, language: NLLanguage?) -> String {
        if text.unicodeScalars.contains(where: { hangulSyllable($0) != nil }) {
            return korean(text)
        }
        switch language {
        case .japanese?:
            return japanese(text)
        case .russian?:
            return cyrillic(text, system: "Russian-Latin/BGN")
        case .ukrainian?:
            return cyrillic(text, system: "Ukrainian-Latin/BGN")
        default:
            break
        }
        if text.unicodeScalars.contains(where: isHan) {
            // Mandarin pinyin, keeping tone marks.
            return transliterate(text, "Any-Latin")
        }
        // Thai, Devanagari, Arabic, Greek, …: plain ASCII reads better than scholarly diacritics.
        return transliterate(text, "Any-Latin; Latin-ASCII")
    }

    private static func transliterate(_ text: String, _ system: String) -> String {
        tidy(text.applyingTransform(StringTransform(system), reverse: false) ?? text)
    }

    /// BGN writes a lone capital Я as "YA", so transliterate lowercase and restore the first capital.
    private static func cyrillic(_ text: String, system: String) -> String {
        let latin = transliterate(text.lowercased(), system)
        guard text.first?.isUppercase == true else { return latin }
        return latin.prefix(1).uppercased() + latin.dropFirst()
    }

    /// The particles は, へ and を are said "wa", "e" and "o", but the tokenizer, which gives them as
    /// tokens of their own, reads them as written.
    private static let japaneseParticles = ["は": "wa", "へ": "e", "を": "o"]

    /// Kanji have context-dependent readings, so tokenize with the Japanese tokenizer and use
    /// each word's reading; a plain Any-Latin transform would read kanji as Chinese. It splits
    /// 待って into 待っ and て, and some small vowels from the kana they belong to, so those are
    /// put back together.
    private static func japanese(_ text: String) -> String {
        let string = text as NSString
        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            text as CFString,
            CFRange(location: 0, length: string.length),
            kCFStringTokenizerUnitWordBoundary,
            NSLocale(localeIdentifier: "ja") as CFLocale
        )

        var words: [String] = []
        var lastEnd = 0
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = string.substring(with: NSRange(location: range.location, length: range.length))
            let reading: String
            if let particle = japaneseParticles[token] {
                reading = particle
            } else if let transcription = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String {
                reading = transcription
            } else {
                reading = token.applyingTransform(StringTransform("Any-Latin"), reverse: false) ?? token
            }
            // Only kana with nothing in between: the っ of あっ 今日も or あっ今日も just ends the first
            // word, as the tokenizer keeps words like 真っ赤 whole.
            if let last = words.last, range.location == lastEnd,
               token.unicodeScalars.first.map(isKana) == true, isOneWord(last, reading) {
                words[words.count - 1] = last + reading
            } else {
                words.append(reading)
            }
            lastEnd = range.location + range.length
        }
        return tidy(words.map(spellingSmallKana).joined(separator: " "))
    }

    /// Whether `next`, the reading of the kana right after the token read as `last`, belongs to the
    /// same word: `last` ends in a っ that doubles its consonant, or it starts with a small kana.
    private static func isOneWord(_ last: String, _ next: String) -> Bool {
        if last.hasSuffix("~tsu"), let first = next.first, consonantsDoubled.contains(first) {
            return true
        }
        return next.hasPrefix("~") && last.last?.isLetter == true
    }

    /// The first letters a っ before them doubles; before others it's only a short stop.
    private static let consonantsDoubled = "bcdfghjkpstz"

    /// The tokenizer writes small kana as "~" and the full-size one ("ma~tsute" for 待って,
    /// "vu~aiorin" for ヴァイオリン). These patterns, replaced in order, spell them as they're said.
    private static let smallKanaSpellings: [(pattern: String, spelling: String)] = [
        // っ doubles the consonant after it, with a t before ch (itchatta for 行っちゃった), and
        // isn't written anywhere else, such as at the end of a line.
        ("(?:~ts[uū])+(?=ch)", "t"),
        ("(?:~ts[uū])+([\(consonantsDoubled)])", "$1$1"),
        ("~ts[uū]", ""),
        // ヴァ is va, ツェ tse, スィ si and トゥ tu.
        ("(v|f|ts)u~([aāiīeēoō])", "$1$2"),
        ("([sz])u~([iī])", "$1$2"),
        ("([td])o~([uū])", "$1$2"),
        // クァ is kwa. ウィ is wi and イェ ye, when the ウ or イ doesn't end another kana (ku, ki).
        ("([kg])u~w?([aāiīeēoō])", "$1w$2"),
        ("(?<![bcdfghjkmprstvwyz])u~([aāiīeēoō])", "w$1"),
        ("(?<![a-z])i~([eē])", "y$1"),
        // デュ is dyu, フュ fyu, and ギョ gyo where the tokenizer splits it.
        ("([td])e~y", "$1y"),
        ("([fv])u~y", "$1y"),
        ("(sh|ch|j)i~y", "$1"),
        ("([bghkmnpr])i~y", "$1y"),
        // Any other just draws the vowel out: saa for さぁ, nee for ねぇ.
        ("~(?=\\p{L})", "")
    ]

    private static func spellingSmallKana(_ word: String) -> String {
        guard word.contains("~") else { return word }
        return smallKanaSpellings.reduce(word) { word, rule in
            word.replacingOccurrences(of: rule.pattern, with: rule.spelling, options: .regularExpression)
        }
    }

    // MARK: Korean

    private static let koreanInitials = [
        "g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h"
    ]
    private static let koreanVowels = [
        "a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i"
    ]
    /// Final consonants (받침) as pronounced at the end of a syllable, by jongseong index.
    private static let koreanFinals = [
        "", "k", "k", "k", "n", "n", "n", "t", "l", "k", "m", "l", "l", "l", "p", "l",
        "m", "p", "p", "t", "t", "ng", "t", "t", "k", "t", "p", "t"
    ]
    /// Before a silent ㅇ the final carries over: (what stays, what becomes the next initial).
    private static let koreanLiaison: [(stay: String, move: String)] = [
        ("", ""), ("", "g"), ("", "kk"), ("k", "s"), ("", "n"), ("n", "j"), ("", "n"), ("", "d"),
        ("", "r"), ("l", "g"), ("l", "m"), ("l", "b"), ("l", "s"), ("l", "t"), ("l", "p"), ("", "r"),
        ("", "m"), ("", "b"), ("p", "s"), ("", "s"), ("", "ss"), ("ng", ""), ("", "j"), ("", "ch"),
        ("", "k"), ("", "t"), ("", "p"), ("", "")
    ]
    /// ㄱ, ㄷ and ㅈ as initials (by choseong index) as they sound next to ㅎ.
    private static let koreanAspiratedInitials = [0: "k", 3: "t", 12: "ch"]
    /// Finals (by jongseong index) that merge with a following ㅎ into an aspirated initial.
    private static let koreanAspiratedFinals = [1: "k", 7: "t", 17: "p", 19: "t", 22: "ch"]

    /// Revised Romanization with the common sound changes (liaison, ㄹ assimilation,
    /// nasalization, aspiration). ICU's Hangul transform is letter-by-letter, e.g. "naleul" for 나를.
    private static func korean(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var output = ""
        var carriedInitial: String?

        for (index, scalar) in scalars.enumerated() {
            guard let syllable = hangulSyllable(scalar) else {
                output.unicodeScalars.append(scalar)
                carriedInitial = nil
                continue
            }

            output += carriedInitial ?? koreanInitials[syllable.initial]
            carriedInitial = nil
            output += koreanVowels[syllable.vowel]

            let final = syllable.final
            guard final > 0 else { continue }
            let nextInitial = index + 1 < scalars.count ? hangulSyllable(scalars[index + 1])?.initial : nil

            switch nextInitial {
            case 11?: // silent ㅇ
                output += koreanLiaison[final].stay
                carriedInitial = koreanLiaison[final].move
            case let next? where [6, 15, 27].contains(final) && koreanAspiratedInitials[next] != nil:
                // ㅎ goes silent and makes a following ㄱ/ㄷ/ㅈ aspirated, while ㄶ and ㅀ keep
                // their ㄴ and ㄹ: 좋다 → jota, 많다 → manta.
                output += final == 27 ? "" : koreanFinals[final]
                carriedInitial = koreanAspiratedInitials[next]
            case 18? where koreanAspiratedFinals[final] != nil:
                // A following ㅎ merges with ㄱ/ㄷ/ㅂ/ㅅ/ㅈ the same way: 축하 → chuka.
                carriedInitial = koreanAspiratedFinals[final]
            case 5? where final == 4 || final == 8, // ㄴ/ㄹ + ㄹ → ll
                 2? where final == 8:               // ㄹ + ㄴ → ll
                output += "l"
                carriedInitial = "l"
            case 2?, 6?: // ㄴ/ㅁ nasalize the final before them
                output += koreanNasalFinal(final)
            default:
                output += koreanFinals[final]
            }
        }
        return tidy(output)
    }

    private static func koreanNasalFinal(_ final: Int) -> String {
        switch final {
        case 1, 2, 3, 9, 24: return "ng"
        case 7, 19, 20, 22, 23, 25, 27: return "n"
        case 14, 17, 18, 26: return "m"
        default: return koreanFinals[final]
        }
    }

    private static func hangulSyllable(_ scalar: Unicode.Scalar) -> (initial: Int, vowel: Int, final: Int)? {
        guard (0xAC00...0xD7A3).contains(scalar.value) else { return nil }
        let index = Int(scalar.value - 0xAC00)
        return (index / 588, (index % 588) / 28, index % 28)
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    /// Hiragana and katakana letters, full and halfwidth; not kana punctuation such as ・,
    /// which Chinese lyrics use too.
    private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.properties.isAlphabetic else { return false }
        return (0x3040...0x30FF).contains(scalar.value)
            || (0x31F0...0x31FF).contains(scalar.value)
            || (0xFF66...0xFF9F).contains(scalar.value)
    }

    private static func isCyrillic(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic && (0x0400...0x052F).contains(scalar.value)
    }

    // MARK: Helpers

    /// Collapses runs of whitespace and drops spaces before closing punctuation.
    private static func tidy(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" ([,.!?;:)\]」』])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// True when the text has letters outside the Latin script (CJK, kana, Hangul, Cyrillic, …).
    private static func containsNonLatinLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            guard scalar.properties.isAlphabetic, scalar.value >= 0x0370 else { return false }
            let latinBlocks: [ClosedRange<UInt32>] = [
                0x1E00...0x1EFF, // Latin Extended Additional (Vietnamese)
                0x2C60...0x2C7F, // Latin Extended-C
                0xA720...0xA7FF, // Latin Extended-D
                0xFF21...0xFF5A  // Fullwidth Latin
            ]
            return !latinBlocks.contains { $0.contains(scalar.value) }
        }
    }
}
