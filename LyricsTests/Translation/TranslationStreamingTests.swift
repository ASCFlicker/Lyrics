import Foundation
import NaturalLanguage
import SwiftUI
import Testing
@testable import Lyrics

@Suite("Streamed translation updates")
struct TranslationStreamingTests {
    @MainActor
    @Test func eachResponsePublishesAllMatchingLinesOnce() throws {
        let german = LyricsTranslation.SourceGroup(
            language: .german, source: Locale.Language(identifier: "de"),
            lines: [LyricLine(id: 5, time: 0, text: " Gift\n"),
                    LyricLine(id: 14, time: 2, text: "Berlin"),
                    LyricLine(id: 32, time: 4, text: "Gift")]
        )
        let english = LyricsTranslation.SourceGroup(
            language: .english, source: Locale.Language(identifier: "en"),
            lines: [LyricLine(id: 8, time: 1, text: "Gift"),
                    LyricLine(id: 20, time: 3, text: "Saved")]
        )
        let groups = [german, english]
        let input = LyricsTranslation.Input(trackID: "song", lines: groups.flatMap(\.lines),
                                            languages: [5: .german, 8: .english, 14: .german, 20: .english, 32: .german],
                                            preferred: .fast)
        var saved: LyricsTranslation.Translations = [.english: ["Saved": "cached"]]
        func projection() -> TranslatedLyrics {
            var result = LyricsTranslation.lyrics(for: groups, waiting: [.german, .english],
                                                  trackID: input.trackID, from: saved)
            result.input = input
            result.failed = true
            return result
        }

        var shown = projection()
        var publications = 0
        let binding = Binding(get: { shown }, set: {
            shown = $0
            publications += 1
        })
        let ids = german.lineIDsByText
        // Out of order, then a repeated response that hides a previously visible translation.
        let responses = [("Berlin", "BERLIN"), ("Gift", "poison"), ("Gift", "gift")]
        for (offset, response) in responses.enumerated() {
            let (text, translation) = response
            let matches = try #require(ids[text])
            binding.wrappedValue.apply(translation, for: text, to: matches)
            saved[.german, default: [:]][text] = translation
            #expect(publications == offset + 1)
            #expect(shown == projection())
        }
        #expect(shown.pending == [8])
        #expect(shown.lines == [20: "cached"])
    }
}
