import SwiftUI
import Testing
@testable import Lyrics

/// A row is only built again when it isn't equal to the one before, so all that it shows has to count.
@MainActor
@Suite("Lyric rows built again")
struct LyricRowTests {
    private static let space = NamedCoordinateSpace.named("test")
    private let hold = LyricHold()
    private let visibleLines = VisibleLyricLines()
    private let values = LyricRow.Values(index: 3, line: LyricLine(id: 3, time: 9, text: "Porch light"), offset: 1)

    private func row(_ values: LyricRow.Values, hold: LyricHold? = nil) -> LyricRow {
        LyricRow(values: values, space: Self.space, hold: hold ?? self.hold, visibleLines: visibleLines, select: {}, place: { _ in })
    }

    @Test func newClosuresAloneLeaveARowAsItIs() {
        #expect(row(values) == row(values))
    }

    @Test func whateverARowShowsBuildsItAgain() {
        let changes: [(String, (inout LyricRow.Values) -> Void)] = [
            ("index", { $0.index = 4 }),
            ("text", { $0.line = LyricLine(id: 3, time: 9, text: "Porch lights") }),
            ("time", { $0.line = LyricLine(id: 3, time: 10, text: "Porch light") }),
            ("romanized", { $0.romanized = "a" }),
            ("translated", { $0.translated = "a" }),
            ("isTranslating", { $0.isTranslating = true }),
            ("offset", { $0.offset = 0 }),
            ("isLarge", { $0.isLarge = true }),
            ("isBrowsing", { $0.isBrowsing = true }),
            ("isScrubbing", { $0.isScrubbing = true }),
            ("isPulled", { $0.isPulled = true }),
            ("isKept", { $0.isKept = true }),
            ("isInSight", { $0.isInSight = false }),
            ("canSelect", { $0.canSelect = true }),
            ("tracksFlight", { $0.tracksFlight = true }),
            ("flight", { $0.flight = .init(space: .global, offset: .zero) })
        ]
        for (name, change) in changes {
            var changed = values
            change(&changed)
            #expect(row(changed) != row(values), "\(name)")
        }
        #expect(row(values, hold: LyricHold()) != row(values))
    }

    #if os(macOS)
    /// A balanced line can give back a narrower width. Balancing it again at that width in
    /// the host can shift the text even when the number of lines stays the same.
    @Test func theHostBalancesAtTheWidthTheRowWasOffered() async throws {
        var values = values
        values.line = LyricLine(id: 3, time: 9, text: "你好世界今天下雨了 I love the stars")
        values.offset = 0
        let window = await HostedWindow(size: CGSize(width: 224, height: 200)) {
            row(values).coordinateSpace(Self.space)
        }
        defer { window.close() }
        let view = try #require(window.views(LayerLookView.self).first)
        #expect(view.hosting?.frame.width == 224)
    }

    private final class Contrast: ObservableObject {
        @Published var value: ColorSchemeContrast
        init(_ value: ColorSchemeContrast) { self.value = value }
    }

    private struct InContrast: View {
        @ObservedObject var contrast: Contrast
        let row: LyricRow

        var body: some View {
            row.coordinateSpace(LyricRowTests.space).environment(\._colorSchemeContrast, contrast.value)
        }
    }

    private func picture(of window: HostedWindow) throws -> Data {
        let hosting = try #require(window.views(LayerLookView.self).first?.hosting)
        let picture = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: picture)
        return try #require(picture.tiffRepresentation)
    }

    /// The reading is brighter then, in a line that has nothing else about it changed.
    @Test func aRowFollowsIncreasedContrast() async throws {
        var values = values
        values.offset = 0
        values.romanized = "Reading"
        let contrast = Contrast(.standard), row = row(values), size = CGSize(width: 400, height: 200)
        let window = await HostedWindow(size: size) { InContrast(contrast: contrast, row: row) }
        let standard = await HostedWindow(size: size) { InContrast(contrast: Contrast(.standard), row: row) }
        let increased = await HostedWindow(size: size) { InContrast(contrast: Contrast(.increased), row: row) }
        defer { for window in [window, standard, increased] { window.close() } }
        try #require(try picture(of: standard) != picture(of: increased))
        // SwiftUI compares views of a kind only from the second time on.
        for value in [ColorSchemeContrast.increased, .standard, .increased] {
            contrast.value = value
            await window.settle()
            #expect(try picture(of: window) == picture(of: value == .increased ? increased : standard))
        }
    }

    /// Out of sight, a line sung a while ago is still there for VoiceOver to read and play from.
    @Test func aLineSungAWhileAgoCanStillBeRead() async {
        var sung = values, picked = 0
        sung.offset = -2
        sung.isInSight = false
        sung.canSelect = true
        sung.romanized = "Reading"
        let window = await HostedWindow(size: CGSize(width: 400, height: 200), readsAccessibility: true) {
            LyricRow(values: sung, space: Self.space, hold: hold, visibleLines: visibleLines, select: { picked += 1 }, place: { _ in })
                .coordinateSpace(Self.space)
        }
        defer { window.close() }
        #expect(window.elements.map(\.label) == ["Porch light, Reading"])
        #expect(await window.press("Porch light, Reading"))
        #expect(picked == 1)
    }

    @Test func aTranslationOnItsWayIsReadAsSuch() async {
        var values = values
        values.isTranslating = true
        let window = await HostedWindow(size: CGSize(width: 400, height: 200), readsAccessibility: true) {
            LyricRow(values: values, space: Self.space, hold: hold, visibleLines: visibleLines, select: {}, place: { _ in })
                .coordinateSpace(Self.space)
        }
        defer { window.close() }
        #expect(window.elements.map(\.label) == ["Porch light, Translating"])
    }

    /// Only a line in sight can be clicked, yet VoiceOver finds one that isn't in the same place.
    @Test func aLineOutOfSightTakesNoClicks() async throws {
        var frames: [CGRect] = []
        for isInSight in [true, false] {
            var shown = values, picked = 0
            shown.isInSight = isInSight
            shown.canSelect = true
            let window = await HostedWindow(size: CGSize(width: 400, height: 200), readsAccessibility: true) {
                LyricRow(values: shown, space: Self.space, hold: hold, visibleLines: visibleLines, select: { picked += 1 }, place: { _ in })
                    .coordinateSpace(Self.space)
            }
            defer { window.close() }
            let frame = try #require(window.elements.first?.frame)
            frames.append(frame)
            await window.click(CGPoint(x: 60, y: 100))
            #expect(picked == (isInSight ? 1 : 0))
        }
        #expect(frames[0] == frames[1] && frames[0].height > 0, "\(frames)")
    }
    #endif
}
