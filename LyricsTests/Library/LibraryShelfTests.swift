#if os(macOS)
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("Recently Played shelf")
struct LibraryShelfTests {
    /// At the largest text sizes a card is as wide as the rows below the shelf, up to 400
    /// points; at the others it's as wide as its cover.
    @Test(arguments: [
        (DynamicTypeSize.large, 382.0, 142.0),
        (.xxxLarge, 382, 142),
        (.accessibility2, 382, 342),
        (.accessibility5, 320, 280),
        (.accessibility2, 900, 400),
    ])
    func cardsTakeTheShelfsMarginsOffOnce(type: DynamicTypeSize, width: CGFloat, card: CGFloat) async throws {
        let model = LibraryModel(isDemo: true)
        await model.loadRecentlyPlayedIfNeeded()
        let song = try #require(model.recentlyPlayed.value?.first).track
        let window = await HostedWindow(size: CGSize(width: width, height: 500), readsAccessibility: true) {
            VStack(alignment: .leading) {
                LibraryRecentlyPlayedShelf(model: model, inset: 20)
                Spacer(minLength: 0)
            }
            .dynamicTypeSize(type)
        }
        defer { window.close() }

        let label = "\(song.name), \(song.artistNames)"
        #expect(await waitUntil(timeout: .seconds(5)) { window.elements.contains { $0.label == label } })
        let frame = try #require(window.elements.first { $0.label == label }).frame
        #expect(abs(frame.minX - 20) < 1)
        #expect(abs(frame.width - card) < 1)
    }
}
#endif
