// From the repo root, on macOS:
// dir=$(mktemp -d /tmp/translation.XXXXXXXX)
// swiftc -O -whole-module-optimization Lyrics/Lyrics/LyricLine.swift Lyrics/Views/LyricsTranslation.swift Benchmarks/translation/main.swift -o "$dir/bench" && "$dir/bench"
import Foundation
import NaturalLanguage
import SwiftUI

// Link the production modifier without bringing the disk cache or services into this executable.
actor LyricsCache {
    static let shared = LyricsCache()
    func translations(for trackID: String, key: String) -> [String: String] { fatalError() }
    func addTranslations(_ translations: [String: String], for trackID: String, key: String) { fatalError() }
}

func benchmark(count: Int, distinct: Int) {
    let lines = (0..<count).map { id in
        LyricLine(id: id, time: Double(id), text: "  Ligne de test numéro \(id % distinct)\n")
    }
    let group = LyricsTranslation.SourceGroup(language: .french, source: Locale.Language(identifier: "fr"), lines: lines)
    let responses = LyricsTranslation.texts(in: lines, from: count / 2).enumerated().map { index, text in
        (text, index.isMultiple(of: 10) ? text.uppercased() : "Translated line number \(index)")
    }

    func stream(indexed: Bool, verify: Bool = false) {
        var translations: LyricsTranslation.Translations = [:]
        func project() -> TranslatedLyrics {
            LyricsTranslation.lyrics(for: [group], waiting: [.french], trackID: "song", from: translations)
        }

        // Keep the published snapshot alive during mutation, including dictionary and set copies.
        var published = project()
        let binding = Binding(get: { published }, set: { published = $0 })
        let ids = indexed ? group.lineIDsByText : [:]
        let texts = indexed ? [] : group.texts
        for (text, translation) in responses {
            translations[.french, default: [:]][text] = translation
            if indexed {
                binding.wrappedValue.apply(translation, for: text, to: ids[text]!)
                if verify { precondition(published == project()) }
            } else {
                precondition(texts.contains(text))
                binding.wrappedValue = project()
            }
        }
        precondition(published.pending.isEmpty)
    }

    stream(indexed: true, verify: true)
    stream(indexed: false)
    var full = [Duration]()
    var indexed = [Duration]()
    for round in 0..<7 {
        for useIndex in [round.isMultiple(of: 2), !round.isMultiple(of: 2)] {
            let elapsed = ContinuousClock().measure { stream(indexed: useIndex) }
            if useIndex { indexed.append(elapsed) } else { full.append(elapsed) }
        }
    }
    print("\(count) lines / \(responses.count) responses, median of 7: full \(full.sorted()[3]), indexed \(indexed.sorted()[3])")
}

benchmark(count: 80, distinct: 52)
benchmark(count: 600, distinct: 500)
