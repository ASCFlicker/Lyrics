import Foundation
import NaturalLanguage

/// On-device romanization: pinyin for Chinese, romaji for Japanese, Revised Romanization for
/// Korean, BGN for Russian/Ukrainian, and ASCII transliteration for other non-Latin scripts.
enum Romanizer {
    /// Dominant language of a song's lyrics, or `nil` when it can't be told.
    static func language(of lines: [LyricLine]) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(lines.map(\.text).joined(separator: "\n"))
        return recognizer.dominantLanguage
    }

    /// Romanized text keyed by line id. Lines already in Latin script are left out,
    /// so the result is empty for English (and similar) songs.
    static func romanize(_ lines: [LyricLine], language: NLLanguage?) -> [Int: String] {
        var result: [Int: String] = [:]
        for line in lines where containsNonLatinLetters(line.text) {
            let latin = romanize(line.text, language: language)
            if !latin.isEmpty, latin != line.text {
                result[line.id] = latin
            }
        }
        return result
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

    // MARK: Transforms

    private static func romanize(_ text: String, language: NLLanguage?) -> String {
        if language == .japanese {
            return japanese(text)
        }
        if text.unicodeScalars.contains(where: { hangulSyllable($0) != nil }) {
            return korean(text)
        }
        switch language {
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

    /// Kanji have context-dependent readings, so tokenize with the Japanese tokenizer and use
    /// each word's reading; a plain Any-Latin transform would read kanji as Chinese.
    private static func japanese(_ text: String) -> String {
        let string = text as NSString
        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            text as CFString,
            CFRange(location: 0, length: string.length),
            kCFStringTokenizerUnitWordBoundary,
            NSLocale(localeIdentifier: "ja") as CFLocale
        )

        var parts: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = string.substring(with: NSRange(location: range.location, length: range.length))
            if let reading = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String {
                parts.append(reading)
            } else {
                parts.append(token.applyingTransform(StringTransform("Any-Latin"), reverse: false) ?? token)
            }
        }
        return tidy(parts.joined(separator: " "))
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

    /// Revised Romanization with the common sound changes (liaison, ㄹ assimilation,
    /// nasalization). ICU's Hangul transform is letter-by-letter, e.g. "naleul" for 나를.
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
