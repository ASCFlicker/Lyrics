import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias PlatformImage = NSImage

enum PlayerStyle {
    static let rowArtworkSide: CGFloat = 44
}

/// Minimal stand-in matching ArtworkCache's cost accounting, thumbnail decode, and load coalescing.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    static let rowThumbnails = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))

    private let cache = NSCache<NSURL, PlatformImage>()
    let thumbnailPixels: Int?
    let name: String
    private var loads: [URL: Task<(image: PlatformImage, cost: Int)?, Never>] = [:]
    private(set) var fetchCount = 0
    private(set) var fetchedURLs: [URL] = []
    private(set) var totalStoredBytes = 0
    private var storedKeys = Set<URL>()

    init(thumbnailPixels: Int? = nil, name: String? = nil) {
        self.thumbnailPixels = thumbnailPixels
        self.name = name ?? (thumbnailPixels.map { "rowThumbnails(\($0)px)" } ?? "shared")
        cache.countLimit = 300
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func reset() {
        cache.removeAllObjects()
        loads.removeAll()
        fetchCount = 0
        fetchedURLs.removeAll()
        totalStoredBytes = 0
        storedKeys.removeAll()
    }

    static func imageCost(_ image: PlatformImage) -> Int {
        if let bitmap = image.representations.first as? NSBitmapImageRep,
           bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 {
            return max(1, bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(ceil(image.size.width)) * Int(ceil(image.size.height)) * 4)
    }

    func cachedImage(for url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: PlatformImage, for url: URL, cost: Int? = nil) {
        let bytes = cost ?? Self.imageCost(image)
        cache.setObject(image, forKey: url as NSURL, cost: bytes)
        if storedKeys.insert(url).inserted {
            totalStoredBytes += bytes
        }
    }

    func image(for url: URL, dataProvider: @escaping @Sendable (URL) async -> Data?) async -> PlatformImage? {
        if let cached = cachedImage(for: url) { return cached }
        if let load = loads[url] { return await load.value?.image }
        fetchCount += 1
        fetchedURLs.append(url)
        let load = Task<(image: PlatformImage, cost: Int)?, Never> { [thumbnailPixels] in
            guard let data = await dataProvider(url) else { return nil }
            guard let thumbnailPixels else {
                guard let image = PlatformImage(data: data) else { return nil }
                return (image, Self.imageCost(image))
            }
            guard let cg = Self.thumbnail(data, pixels: thumbnailPixels) else { return nil }
            return (NSImage(cgImage: cg, size: .zero), max(1, cg.bytesPerRow * cg.height))
        }
        loads[url] = load
        let result = await load.value
        loads[url] = nil
        if let result {
            store(result.image, for: url, cost: result.cost)
            return result.image
        }
        return nil
    }

    nonisolated static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
        guard pixels > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) > 0 else { return nil }
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        let maxPixel = max(pixels, Int(ceil(Double(pixels) * Double(longEdge) / Double(shortEdge))))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

@MainActor
final class NowPlayingArtwork {
    private(set) var image: PlatformImage?
    private(set) var shownURL: URL?

    func show(_ image: PlatformImage?, for url: URL?) {
        self.image = image
        self.shownURL = url
    }

    func isOf(_ track: Track) -> Bool {
        shownURL != nil && shownURL == track.artworkURL
    }
}

enum SyntheticFixtures {
    static func makeJPEG(side: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = context.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        precondition(CGImageDestinationFinalize(dest))
        return data as Data
    }
}

struct ScenarioResult {
    let name: String
    let beforeFetches: Int
    let afterFetches: Int
    let beforeBytes: Int
    let afterBytes: Int
    let note: String
}

@main
@MainActor
struct Benchmark {
    static func main() async {
        let url640 = URL(string: "synthetic://cover/640")!
        let url300 = URL(string: "synthetic://cover/300")!
        let url64 = URL(string: "synthetic://cover/64")!
        let other640 = URL(string: "synthetic://other/640")!
        let other300 = URL(string: "synthetic://other/300")!

        let payloads: [URL: Data] = [
            url640: SyntheticFixtures.makeJPEG(side: 640, red: 0.2, green: 0.4, blue: 0.8),
            url300: SyntheticFixtures.makeJPEG(side: 300, red: 0.2, green: 0.4, blue: 0.8),
            url64: SyntheticFixtures.makeJPEG(side: 64, red: 0.2, green: 0.4, blue: 0.8),
            other640: SyntheticFixtures.makeJPEG(side: 640, red: 0.8, green: 0.2, blue: 0.3),
            other300: SyntheticFixtures.makeJPEG(side: 300, red: 0.8, green: 0.2, blue: 0.3)
        ]

        let dataProvider: @Sendable (URL) async -> Data? = { url in
            await Task.yield()
            return payloads[url]
        }

        let track3 = Track(
            id: "t1", name: "Three Sizes",
            album: Album(name: "A", images: [
                SpotifyImage(url: url640.absoluteString, width: 640, height: 640),
                SpotifyImage(url: url300.absoluteString, width: 300, height: 300),
                SpotifyImage(url: url64.absoluteString, width: 64, height: 64)
            ])
        )
        let track1 = Track(
            id: "t2", name: "Single Size",
            album: Album(name: "B", images: [
                SpotifyImage(url: url640.absoluteString, width: 640, height: 640)
            ])
        )
        let trackOther = Track(
            id: "t3", name: "Next Track",
            album: Album(name: "C", images: [
                SpotifyImage(url: other640.absoluteString, width: 640, height: 640),
                SpotifyImage(url: other300.absoluteString, width: 300, height: 300)
            ])
        )

        func run(
            _ name: String,
            track: Track,
            preloadFullInShared: Bool = false,
            showInNowPlaying: Bool = false,
            preloadThumbInRows: Bool = false,
            alsoLoadAppShell: Bool = false,
            alsoLoadTrackRow: Bool = false,
            note: String = ""
        ) async -> ScenarioResult {
            // BEFORE: MiniPlayer always fetched track.artworkURL(fitting: 44) via .shared.
            let bShared = ArtworkCache(thumbnailPixels: nil, name: "shared")
            let bRows = ArtworkCache(thumbnailPixels: 132, name: "rows")
            let bArtwork = NowPlayingArtwork()
            if preloadFullInShared { _ = await bShared.image(for: url640, dataProvider: dataProvider) }
            if showInNowPlaying { bArtwork.show(bShared.cachedImage(for: url640), for: url640) }
            if preloadThumbInRows { _ = await bRows.image(for: url300, dataProvider: dataProvider) }
            let bStartFetches = bShared.fetchCount + bRows.fetchCount
            let bStartBytes = bShared.totalStoredBytes + bRows.totalStoredBytes
            async let bShell: PlatformImage? = alsoLoadAppShell ? bShared.image(for: track.artworkURL!, dataProvider: dataProvider) : nil
            async let bMini: PlatformImage? = bShared.image(for: track.artworkURL(fitting: 44)!, dataProvider: dataProvider)
            async let bRow: PlatformImage? = alsoLoadTrackRow ? bRows.image(for: track.artworkURL(fitting: 44)!, dataProvider: dataProvider) : nil
            _ = await (bShell, bMini, bRow)
            let beforeFetches = (bShared.fetchCount + bRows.fetchCount) - bStartFetches
            let beforeBytes = (bShared.totalStoredBytes + bRows.totalStoredBytes) - bStartBytes

            // AFTER: MiniPlayer.coverSource chooses matching image / shared cached / rowThumbnails / shared coalesce.
            let aShared = ArtworkCache(thumbnailPixels: nil, name: "shared")
            let aRows = ArtworkCache(thumbnailPixels: 132, name: "rows")
            let aArtwork = NowPlayingArtwork()
            if preloadFullInShared { _ = await aShared.image(for: url640, dataProvider: dataProvider) }
            if showInNowPlaying { aArtwork.show(aShared.cachedImage(for: url640), for: url640) }
            if preloadThumbInRows { _ = await aRows.image(for: url300, dataProvider: dataProvider) }
            let aStartFetches = aShared.fetchCount + aRows.fetchCount
            let aStartBytes = aShared.totalStoredBytes + aRows.totalStoredBytes
            let source = MiniPlayer.coverSource(for: track, artwork: aArtwork, sharedCache: aShared, rowCache: aRows)
            async let aShell: PlatformImage? = alsoLoadAppShell ? aShared.image(for: track.artworkURL!, dataProvider: dataProvider) : nil
            async let aMini: PlatformImage? = {
                switch source {
                case .image(let image): return image
                case .url(let url, let cache):
                    guard let url else { return nil }
                    return await cache.image(for: url, dataProvider: dataProvider)
                }
            }()
            async let aRow: PlatformImage? = alsoLoadTrackRow ? aRows.image(for: track.artworkURL(fitting: 44)!, dataProvider: dataProvider) : nil
            _ = await (aShell, aMini, aRow)
            let afterFetches = (aShared.fetchCount + aRows.fetchCount) - aStartFetches
            let afterBytes = (aShared.totalStoredBytes + aRows.totalStoredBytes) - aStartBytes

            return ScenarioResult(
                name: name,
                beforeFetches: beforeFetches,
                afterFetches: afterFetches,
                beforeBytes: beforeBytes,
                afterBytes: afterBytes,
                note: note
            )
        }

        var results: [ScenarioResult] = []
        results.append(await run(
            "1. Matching NowPlayingArtwork (3 sizes)",
            track: track3, preloadFullInShared: true, showInNowPlaying: true,
            note: "reuses artwork.image"
        ))
        results.append(await run(
            "2. Cached shared full cover before CoverLook",
            track: track3, preloadFullInShared: true, showInNowPlaying: false,
            note: "reuses shared[640]"
        ))
        results.append(await run(
            "3. Cached rowThumbnails, full cover uncached",
            track: track3, preloadThumbInRows: true, alsoLoadAppShell: false,
            note: "frame-1 rowThumbnails hit"
        ))
        results.append(await run(
            "4. Cold start (3 sizes) + AppShell",
            track: track3, alsoLoadAppShell: true,
            note: "132px rowThumb vs 300px shared"
        ))
        results.append(await run(
            "5. Cold start (3 sizes) + AppShell + TrackRow",
            track: track3, alsoLoadAppShell: true, alsoLoadTrackRow: true,
            note: "coalesced in rowThumbnails"
        ))
        results.append(await run(
            "6. Cold start (1 size 640) + AppShell",
            track: track1, alsoLoadAppShell: true,
            note: "coalesced in shared"
        ))

        // Verify grace period produces zero stale art.
        let gShared = ArtworkCache(thumbnailPixels: nil, name: "shared")
        let gRows = ArtworkCache(thumbnailPixels: 132, name: "rows")
        let gArtwork = NowPlayingArtwork()
        let oldImg = await gShared.image(for: url640, dataProvider: dataProvider)!
        gArtwork.show(oldImg, for: url640)
        switch MiniPlayer.coverSource(for: trackOther, artwork: gArtwork, sharedCache: gShared, rowCache: gRows) {
        case .image:
            fatalError("FAIL: stale image reused during grace period")
        case .url(let url, let cache):
            precondition(url == other300 && cache === gRows)
        }

        // Verify single URL uses shared cache.
        switch MiniPlayer.coverSource(for: track1, artwork: NowPlayingArtwork(), sharedCache: ArtworkCache(), rowCache: ArtworkCache(thumbnailPixels: 132)) {
        case .url(let url, let cache):
            precondition(url == url640 && cache.name == "shared")
        case .image:
            fatalError("FAIL: unexpected image for uncached single URL")
        }

        print("MiniPlayer 44pt Artwork Synthetic Harness (before vs after)")
        print(String(repeating: "-", count: 96))
        for r in results {
            let bKiB = Double(r.beforeBytes) / 1024.0
            let aKiB = Double(r.afterBytes) / 1024.0
            let saved = Double(r.beforeBytes - r.afterBytes) / 1024.0
            print("\(r.name.padding(toLength: 46, withPad: " ", startingAt: 0)) fetches: \(r.beforeFetches)->\(r.afterFetches)  added: \(String(format: "%6.1f", bKiB))->\(String(format: "%6.1f", aKiB)) KiB  saved: \(String(format: "%6.1f", saved)) KiB  (\(r.note))")
        }
        print(String(repeating: "-", count: 96))
        print("Grace-period stale-art check: PASS")
        print("Single-URL shared-coalesce check: PASS")
    }
}
