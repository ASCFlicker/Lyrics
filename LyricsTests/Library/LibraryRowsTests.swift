import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Lyrics

@Suite("Library display order")
struct LibraryRowsTests {
    private struct Item: Equatable {
        let key: Int
        var name: String
    }

    @Test func thumbnailsFillTheSquareAfterApplyingOrientation() async throws {
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let preview = await ArtworkCache.thumbnail(data as Data, pixels: 100)
        #expect(preview?.width == 100)
        #expect(preview?.height == 200)
        let invalid = await ArtworkCache.thumbnail(Data(), pixels: 100)
        #expect(invalid == nil)
    }

    @Test func recentRowsKeepServerOrderAndStableIDsAcrossPages() {
        var items = (0..<1_000).map { Item(key: 2_000 - $0, name: "Album \($0)") }
        let rows = LibraryRows(items: items, id: \.key)
        #expect(rows[998].id == 1_002)
        #expect(rows[998].index == 998)
        items.removeFirst()
        items.append(Item(key: 1_000, name: "New page"))
        let next = LibraryRows(items: items, id: \.key)
        #expect(next[997].id == rows[998].id)
        #expect(next[997].index == 997)
        #expect(next.last?.item == items.last)
        #expect(LibraryRows(items: [Item](), id: \.key).isEmpty)
    }

    @Test func onlyChangesToTheSourceOrLocaleRepeatAlphabeticalSorting() {
        var items = [Item(key: 0, name: "Mix 11"), Item(key: 1, name: "Mix 2")]
        let order = LibraryOrder<Item>()
        var named = 0
        func keys(_ sort: LibrarySort = .alphabetical, locale: String = "en") -> [Int] {
            let displayed = order.items(items, sort: sort, locale: Locale(identifier: locale)) { item in
                named += 1
                return item.name
            }
            return displayed.map(\.key)
        }

        #expect(keys(.recents) == [0, 1])
        #expect(named == 0)
        #expect(keys() == [1, 0])
        let first = named
        #expect(first > 0)
        #expect(keys() == [1, 0])
        #expect(named == first)
        #expect(keys(locale: "fr") == [1, 0])
        #expect(named > first)

        items[1].name = "Mix 30"
        #expect(keys(locale: "fr") == [0, 1])
        items.append(Item(key: 2, name: "Mix 1"))
        #expect(keys(locale: "fr") == [2, 0, 1])
        items.removeFirst()
        #expect(keys(locale: "fr") == [2, 1])
        #expect(keys(.recents) == [1, 2])
    }
}

@MainActor
@Suite("Collection layout")
struct CollectionLayoutTests {
    @Test func aWideLandscapePageCanPairItsCoverWithTheControls() {
        #expect(CollectionHeader.isHorizontal(isAccessibilitySize: false, width: 600))
        #expect(!CollectionHeader.isHorizontal(isAccessibilitySize: false, width: 350))
        #expect(!CollectionHeader.isHorizontal(isAccessibilitySize: true, width: 900))
    }

    #if os(macOS)
    @Test func actionsFitBesideTheSidebarInTheSmallestWindow() async throws {
        // The 360 pt window leaves 152 pt after the sidebar, row insets and list margins.
        let width: CGFloat = 152
        let window = await HostedWindow(size: CGSize(width: width, height: 460), readsAccessibility: true) {
            CollectionHeader(
                artworkURL: nil, title: "Road Trip", subtitle: "By You", ownCover: .likedSongs,
                onPlay: {}, onShuffle: {}
            )
        }
        defer { window.close() }
        let play = try #require(window.elements.first { $0.label == "Play" }).frame
        let shuffle = try #require(window.elements.first { $0.label == "Shuffle" }).frame
        #expect(play.maxX <= shuffle.minX)
        for frame in [play, shuffle] {
            #expect(frame.minX >= -1)
            #expect(frame.maxX <= width + 1)
        }
    }
    #endif
}

#if os(macOS)
@MainActor
@Suite("Library paging")
struct LibraryPagingTests {
    @Observable
    final class Scroller {
        var position = ScrollPosition(edge: .top)
    }

    /// The next page is asked for about five rows before the end, however many columns there
    /// are, and not when the list opens.
    @Test(arguments: [(1, 400.0), (2, 808.0), (4, 1400.0)])
    func theNextPageIsAskedForFiveRowsBeforeTheEnd(columns: Int, width: CGFloat) async {
        let spotify = StubSpotify()
        func page(_ range: Range<Int>) -> StubResponse {
            .json(LibraryTestData.savedTracksPage(range, total: 500, hasNext: true))
        }
        spotify.stub("GET", "me/tracks", page(0..<50), page(50..<100), page(100..<150))
        let pager = LibraryPager<SavedTrack>(api: spotify.api, itemID: \.track.id) { try await $0.savedTracks() }
        await pager.loadIfNeeded()

        // Rows 60 points high, 16 apart, under Liked Songs' cell.
        let pitch: CGFloat = 76, height: CGFloat = 400
        let rows = (50 + columns) / columns
        let scroller = Scroller()
        let window = await HostedWindow(size: CGSize(width: width, height: height)) {
            PagedList(pager: pager, scroller: scroller)
        }
        defer { window.close() }
        /// Scrolls until row `row`, from 0, has just come up from below.
        func show(row: Int) async {
            scroller.position.scrollTo(y: CGFloat(row) * pitch + 30 - height)
            await window.settle(.milliseconds(300))
        }
        var pages: Int { spotify.requests("GET", "me/tracks").count }

        #expect(pages == 1)
        await show(row: rows - 8)
        #expect(pages == 1)
        await show(row: rows - 4)
        #expect(await waitUntil(timeout: .seconds(5)) { pager.items.count == 100 })
        // Twice as long now, so its end is far away again.
        await window.settle(.milliseconds(300))
        #expect(pages == 2)
    }

    private struct PagedList: View {
        let pager: LibraryPager<SavedTrack>
        @Bindable var scroller: Scroller

        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    LibraryPagedRows(
                        pager: pager,
                        likedSongs: LibraryPager<SavedTrack> { try await $0.savedTracks() },
                        sort: .recents,
                        id: \.track.id,
                        name: \.track.name,
                        empty: .albums,
                        retry: {}
                    ) { saved in
                        Text(saved.track.name).frame(height: 60)
                    }
                }
            }
            .scrollPosition($scroller.position)
        }
    }
}
#endif
