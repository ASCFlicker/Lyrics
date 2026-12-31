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

    /// As `EvenLines` had it, with the hidden words given all of its room.
    private struct Roomy: Layout {
        let lines = EvenLines()
        func makeCache(subviews: Subviews) -> EvenLines.Cache { lines.makeCache(subviews: subviews) }
        func updateCache(_ cache: inout EvenLines.Cache, subviews: Subviews) { lines.updateCache(&cache, subviews: subviews) }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout EvenLines.Cache) -> CGSize {
            lines.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout EvenLines.Cache) {
            for text in subviews { text.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
        }
    }

    /// The hidden words take no room, and leave the line where it was.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func hiddenWordsDoNotReachOut(direction: LayoutDirection) throws {
        let lines = Self.sampleLines + ["שלום עולם, הלילה הזה ארוך מאוד ואין לו סוף", "", "Supercalifragilisticexpialidocious nights"]
        func list(_ layout: some Layout, width: CGFloat) -> (CGFloat, Data) {
            let list = NSHostingView(rootView: ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lines, id: \.self) { line in
                        layout {
                            Text(line.typeset)
                            Text(line.typeset.wordRows).hidden()
                        }
                        .font(PlayerStyle.sung(size: 32))
                    }
                }
                .foregroundStyle(.black)
            }.environment(\.layoutDirection, direction))
            list.frame = CGRect(x: 0, y: 0, width: width, height: 1400)
            let window = NSWindow(contentRect: list.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = list
            list.layoutSubtreeIfNeeded()
            func scroller(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first }
            let picture = list.bitmapImageRepForCachingDisplay(in: list.bounds)
            if let picture { list.cacheDisplay(in: list.bounds, to: picture) }
            return (scroller(list)?.documentView?.frame.height ?? 0, Data(bytes: picture?.bitmapData ?? .allocate(capacity: 0), count: (picture?.bytesPerRow ?? 0) * (picture?.pixelsHigh ?? 0)))
        }
        for width: CGFloat in [220, 340, 480] {
            let (height, picture) = list(EvenLines(), width: width), (roomyHeight, roomy) = list(Roomy(), width: width)
            #expect(height == roomyHeight && height > 100)
            #expect(picture == roomy && picture.contains { $0 != 0 })
        }
    }

    /// Two views with the same line measure it once, however long the app runs.
    @Test func sizesAreSharedButBounded() {
        let known = EvenLines.Known()
        func key(_ text: String) -> EvenLines.CacheKey {
            .init(text: text, size: 32, dynamicTypeSize: .large, legibilityWeight: nil, displayScale: 2, locale: .current, layoutDirection: .leftToRight)
        }
        known.note(CGSize(width: 90, height: 40), of: key("a"), in: 100)
        #expect(known.size(of: key("a"), in: 100) == CGSize(width: 90, height: 40))
        #expect(known.size(of: key("a"), in: 101) == nil && known.size(of: key("b"), in: 100) == nil)
        for width in 0..<3000 { known.note(.zero, of: key("c"), in: CGFloat(width)) }
        #expect(known.count <= EvenLines.Known.limit)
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
