import CoreGraphics
import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Mini player cover source")
struct MiniPlayerArtworkTests {
    private let largeURL = URL(string: "https://i.scdn.co/image/large-640")!
    private let mediumURL = URL(string: "https://i.scdn.co/image/medium-300")!
    private let smallURL = URL(string: "https://i.scdn.co/image/small-64")!
    private let otherLargeURL = URL(string: "https://i.scdn.co/image/other-640")!
    private let otherMediumURL = URL(string: "https://i.scdn.co/image/other-300")!

    private func makeImage(gray: CGFloat = 0.5) throws -> PlatformImage {
        let cg = try #require(Cover.make(side: 64) { context, side in
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        })
        #if os(macOS)
        return PlatformImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        #else
        return PlatformImage(cgImage: cg)
        #endif
    }

    private func makeTrack(id: String = "t1", images: [SpotifyImage]) -> Track {
        Track(
            id: id,
            name: "Song \(id)",
            durationMs: 180_000,
            artists: [Artist(name: "Artist")],
            album: Album(name: "Album", images: images)
        )
    }

    private func threeSizeTrack(id: String = "t1", large: URL? = nil, medium: URL? = nil, small: URL? = nil) -> Track {
        makeTrack(id: id, images: [
            SpotifyImage(url: (large ?? largeURL).absoluteString, width: 640, height: 640),
            SpotifyImage(url: (medium ?? mediumURL).absoluteString, width: 300, height: 300),
            SpotifyImage(url: (small ?? smallURL).absoluteString, width: 64, height: 64)
        ])
    }

    @Test func reusesMatchingNowPlayingArtwork() async throws {
        let art = try makeImage(gray: 0.2)
        let artwork = NowPlayingArtwork(fetch: { _ in art }, sleep: { _ in })
        await artwork.load(largeURL)

        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let track = threeSizeTrack()

        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image(let image):
            #expect(image === art)
        case .url:
            Issue.record("Expected matching NowPlayingArtwork image to be reused")
        }
    }

    @Test func reusesCachedFullImageBeforeNowPlayingFinishes() throws {
        let art = try makeImage(gray: 0.4)
        let artwork = NowPlayingArtwork(fetch: { _ in nil }, sleep: { _ in })
        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        shared.store(art, for: largeURL)

        let track = threeSizeTrack()
        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image(let image):
            #expect(image === art)
        case .url:
            Issue.record("Expected cached shared full-size image to be reused")
        }
    }

    @Test func usesRowThumbnailsForDistinctSmallerURL() {
        let artwork = NowPlayingArtwork(fetch: { _ in nil }, sleep: { _ in })
        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let track = threeSizeTrack()

        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image:
            Issue.record("Expected rowThumbnails URL fallback when full image is not yet available")
        case .url(let url, let cache):
            #expect(url == mediumURL)
            #expect(cache === rows)
        }
    }

    @Test func preservesSharedCacheWhenSingleURLListed() {
        let artwork = NowPlayingArtwork(fetch: { _ in nil }, sleep: { _ in })
        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let track = makeTrack(images: [
            SpotifyImage(url: largeURL.absoluteString, width: 640, height: 640)
        ])

        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image:
            Issue.record("Expected shared URL fallback to coalesce with NowPlayingArtwork")
        case .url(let url, let cache):
            #expect(url == largeURL)
            #expect(cache === shared)
        }
    }

    @Test func preservesSharedCacheWhenOnlyTinyAndLargeURLsListed() {
        let artwork = NowPlayingArtwork(fetch: { _ in nil }, sleep: { _ in })
        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let track = makeTrack(images: [
            SpotifyImage(url: largeURL.absoluteString, width: 640, height: 640),
            SpotifyImage(url: smallURL.absoluteString, width: 64, height: 64)
        ])

        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image:
            Issue.record("Expected shared URL fallback when artworkURL(fitting: 44) resolves to the full URL")
        case .url(let url, let cache):
            #expect(url == largeURL)
            #expect(cache === shared)
        }
    }

    @Test func neverReusesPreviousTracksArtDuringGracePeriod() async throws {
        let oldArt = try makeImage(gray: 0.9)
        let artwork = NowPlayingArtwork(fetch: { url in
            url == largeURL ? oldArt : nil
        }, sleep: { _ in
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        })
        await artwork.load(largeURL)
        #expect(artwork.image === oldArt)

        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let nextTrack = threeSizeTrack(id: "t2", large: otherLargeURL, medium: otherMediumURL)

        switch MiniPlayer.coverSource(for: nextTrack, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image(let image):
            Issue.record("Expected no stale image during track switch, got \(image)")
        case .url(let url, let cache):
            #expect(url == otherMediumURL)
            #expect(cache === rows)
        }
    }

    @Test func sameAlbumTrackSwitchReusesMatchingArtwork() async throws {
        let art = try makeImage(gray: 0.6)
        let artwork = NowPlayingArtwork(fetch: { _ in art }, sleep: { _ in })
        await artwork.load(largeURL)

        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let sameAlbumTrack = threeSizeTrack(id: "t2")

        switch MiniPlayer.coverSource(for: sameAlbumTrack, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image(let image):
            #expect(image === art)
        case .url:
            Issue.record("Expected same-album track switch to reuse matching NowPlayingArtwork")
        }
    }

    @Test func trackWithoutImagesResolvesToNilURL() {
        let artwork = NowPlayingArtwork(fetch: { _ in nil }, sleep: { _ in })
        let shared = ArtworkCache()
        let rows = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))
        let track = makeTrack(images: [])

        switch MiniPlayer.coverSource(for: track, artwork: artwork, sharedCache: shared, rowCache: rows) {
        case .image:
            Issue.record("Expected nil URL for track without artwork")
        case .url(let url, let cache):
            #expect(url == nil)
            #expect(cache === shared)
        }
    }
}
