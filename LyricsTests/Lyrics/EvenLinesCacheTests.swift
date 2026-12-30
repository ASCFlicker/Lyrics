#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("EvenLines cache and lyric update helpers")
struct EvenLinesCacheTests {
    private static let sampleLines = [
        "Streetlights hum a quiet tune",
        "Every rooftop holds a secret of its own, and I've been listening all night long",
        "If the stars forget our names, we'll write them in the sky with chalk and gasoline",
        "Turn it up",
        "こんにちは世界 hello world"
    ]

    private struct KeyedRow: View {
        let text: String
        let size: CGFloat
        let offset: Int
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.legibilityWeight) private var legibilityWeight
        @Environment(\.displayScale) private var displayScale
        @Environment(\.locale) private var locale
        @Environment(\.layoutDirection) private var layoutDirection

        var body: some View {
            EvenLines(cacheKey: .init(
                text: text,
                size: size,
                dynamicTypeSize: dynamicTypeSize,
                legibilityWeight: legibilityWeight,
                displayScale: displayScale,
                locale: locale,
                layoutDirection: layoutDirection
            )) {
                Text(text)
                Text(text.wordRows).hidden()
            }
            .font(PlayerStyle.sung(size: size))
            .opacity(offset == 0 ? 1 : 0.45)
        }
    }

    private struct UnkeyedRow: View {
        let text: String
        let size: CGFloat
        let offset: Int

        var body: some View {
            EvenLines {
                Text(text)
                Text(text.wordRows).hidden()
            }
            .font(PlayerStyle.sung(size: size))
            .opacity(offset == 0 ? 1 : 0.45)
        }
    }

    @Test func keyedAndUnkeyedEvenLinesMatchAcrossWidthsAndSizes() {
        for width: CGFloat in [220, 300, 340, 480] {
            for size: CGFloat in [24, 32, 41] {
                for (index, raw) in Self.sampleLines.enumerated() {
                    let text = raw.typeset
                    let unkeyed = NSHostingView(rootView: UnkeyedRow(text: text, size: size, offset: 0).frame(width: width))
                    let keyed = NSHostingView(rootView: KeyedRow(text: text, size: size, offset: index % 2).frame(width: width))
                    unkeyed.layoutSubtreeIfNeeded()
                    keyed.layoutSubtreeIfNeeded()
                    #expect(keyed.fittingSize == unkeyed.fittingSize, "width=\(width) size=\(size) line=\(index)")
                }
            }
        }
    }

    @Test func keyedEvenLinesInvalidatesWhenTextOrSizeChanges() {
        let short = "Turn it up"
        let long = "If the stars forget our names, we'll write them in the sky with chalk and gasoline".typeset
        let host = NSHostingView(rootView: KeyedRow(text: short, size: 32, offset: 0).frame(width: 260))
        host.layoutSubtreeIfNeeded()
        let shortSize = host.fittingSize

        host.rootView = KeyedRow(text: long, size: 32, offset: 0).frame(width: 260)
        host.layoutSubtreeIfNeeded()
        let longSize = host.fittingSize
        #expect(longSize.height > shortSize.height)

        host.rootView = KeyedRow(text: long, size: 41, offset: 0).frame(width: 260)
        host.layoutSubtreeIfNeeded()
        let biggerSize = host.fittingSize
        #expect(biggerSize.height >= longSize.height)
        #expect(biggerSize != longSize)
    }

    @Test func typesetMatchesReplacingApostrophes() {
        let inputs = [
            "",
            "Plain line without apostrophes",
            "I've been listening all night long",
            "'leading and trailing'",
            "Already smart ’ apostrophe",
            "Mix 'straight' and ’smart’ and 日本語"
        ]
        for input in inputs {
            #expect(input.typeset == input.replacing("'", with: "’"))
        }
    }

    @Test func keptLinesEmptyFastPathUpdatesAfterKeeping() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "KeptLinesFastPath-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let kept = KeptLines(file: url)
        let track = Track(
            id: "fastpath",
            name: "Track",
            durationMs: 120_000,
            artists: [Artist(name: "Artist")],
            album: Album(name: "Album", images: [])
        )
        let line = LyricLine(id: 0, time: 1, text: "Hold on")
        #expect(!kept.isKept(line.text, of: track))
        #expect(!kept.isFirst(line.text, of: track))
        #expect(!kept.isLast(line.text, of: track))

        try kept.keep(KeptLine([line], of: track, ink: nil))
        #expect(kept.isKept(line.text, of: track))
        #expect(kept.isFirst(line.text, of: track))
        #expect(kept.isLast(line.text, of: track))
    }
}
#endif
