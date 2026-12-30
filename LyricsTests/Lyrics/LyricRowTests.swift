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
        LyricRow(values: values, space: Self.space, hold: hold ?? self.hold, visibleLines: visibleLines, select: { _ in }, place: { _ in })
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
    /// Out of sight, a line sung a while ago is still there for VoiceOver to read and play from.
    @Test func aLineSungAWhileAgoCanStillBeRead() async {
        var sung = values, picked = 0
        sung.offset = -2
        sung.isInSight = false
        sung.canSelect = true
        sung.romanized = "Reading"
        let window = await HostedWindow(size: CGSize(width: 400, height: 200), readsAccessibility: true) {
            LyricRow(values: sung, space: Self.space, hold: hold, visibleLines: visibleLines, select: { if $0 == nil { picked += 1 } }, place: { _ in })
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
            LyricRow(values: values, space: Self.space, hold: hold, visibleLines: visibleLines, select: { _ in }, place: { _ in })
                .coordinateSpace(Self.space)
        }
        defer { window.close() }
        #expect(window.elements.map(\.label) == ["Porch light, Translating"])
    }
    #endif
}
