import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Lyrics
#if os(macOS)
import AppKit
#endif

@MainActor
@Suite("Artwork cache and synchronous rendering")
struct ArtworkCacheTests {
    private static func makeJPEG(width: Int = 640, height: Int = 640, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func makeImage(width: Int = 640, height: Int = 640, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> PlatformImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        #if os(macOS)
        return NSImage(cgImage: cgImage, size: .zero)
        #else
        return UIImage(cgImage: cgImage)
        #endif
    }

    private static func tempFiles(count: Int, width: Int = 640, height: Int = 640) throws -> (directory: URL, urls: [URL]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ArtworkCacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let urls = try (0..<count).map { index -> URL in
            let data = try makeJPEG(width: width, height: height, red: CGFloat(index + 1) / CGFloat(count + 1), green: 0.3, blue: 0.7)
            let url = dir.appendingPathComponent("cover-\(index).jpg")
            try data.write(to: url)
            return url
        }
        return (dir, urls)
    }

    @Test func defaultCostLimitsMatchExpectedBudgets() {
        let shared = ArtworkCache()
        #expect(shared.countLimit == 300)
        #expect(shared.totalCostLimit == 96 * 1024 * 1024)

        let libraryRows = ArtworkCache(thumbnailPixels: 180)
        #expect(libraryRows.countLimit == 300)
        #expect(libraryRows.totalCostLimit == 48 * 1024 * 1024)
        #expect(libraryRows.totalCostLimit >= 300 * 180 * 180 * 4)

        let trackRows = ArtworkCache(thumbnailPixels: 132)
        #expect(trackRows.countLimit == 300)
        #expect(trackRows.totalCostLimit == 28 * 1024 * 1024)
        #expect(trackRows.totalCostLimit >= 300 * 132 * 132 * 4)
    }

    @Test func imageCostMatchesDecodedBytes() throws {
        let cgImage = try #require(Cover.make(side: 640) { context, side in
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        })
        #if os(macOS)
        let fromCG = NSImage(cgImage: cgImage, size: .zero)
        #else
        let fromCG = UIImage(cgImage: cgImage)
        #endif
        #expect(ArtworkCache.imageCost(fromCG) == cgImage.bytesPerRow * cgImage.height)

        let jpeg = try Self.makeJPEG(width: 640, height: 640, red: 0.2, green: 0.4, blue: 0.6)
        let fromData = try #require(PlatformImage(data: jpeg))
        #expect(ArtworkCache.imageCost(fromData) == 640 * 640 * 4)
    }

    @Test func fullImageCacheEvictsByCostWellBelowCountLimit() async throws {
        let (dir, urls) = try Self.tempFiles(count: 6, width: 640, height: 640)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 6 × 640×640 RGBA ≈ 9.38 MiB; cap at 3 MiB with countLimit 300 so only cost can evict.
        let cache = ArtworkCache(thumbnailPixels: nil, countLimit: 300, totalCostLimit: 3 * 1024 * 1024)
        for url in urls {
            let loaded = await cache.image(for: url)
            #expect(loaded != nil)
        }
        let remaining = urls.count(where: { cache.cachedImage(for: $0) != nil })
        #expect(remaining < urls.count)
    }

    @Test func thumbnailCacheEvictsByCostWellBelowCountLimit() async throws {
        let (dir, urls) = try Self.tempFiles(count: 6, width: 640, height: 640)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 6 × 180×180 RGBA ≈ 759 KiB; cap at 300 KiB with countLimit 300 so only cost can evict.
        let cache = ArtworkCache(thumbnailPixels: 180, countLimit: 300, totalCostLimit: 300_000)
        for url in urls {
            let loaded = await cache.image(for: url)
            #expect(loaded != nil)
        }
        let remaining = urls.count(where: { cache.cachedImage(for: $0) != nil })
        #expect(remaining < urls.count)
    }

    #if os(macOS)
    private static func centerPixel(of hosting: NSHostingView<some View>, size: CGSize) throws -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let color = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return (color.redComponent, color.greenComponent, color.blueComponent)
    }

    private static func makeOffscreenWindow(size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        return window
    }

    @Test func artworkViewShowsCachedImageOnFirstFrameWithoutWaitingForTask() throws {
        let size = CGSize(width: 60, height: 60)
        let url = URL(string: "https://i.scdn.co/image/cached-first-frame")!
        let cache = ArtworkCache(thumbnailPixels: 180)
        cache.store(try Self.makeImage(width: 180, height: 180, red: 1, green: 0, blue: 0), for: url)

        let window = Self.makeOffscreenWindow(size: size)
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(rootView: ArtworkView(url: url, cornerRadius: 0, cache: cache) {
            Color(red: 0, green: 0, blue: 1)
        }.frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting

        // Snapshot synchronously before `.task` has a turn to run.
        let pixel = try Self.centerPixel(of: hosting, size: size)
        #expect(pixel.r > 0.8)
        #expect(pixel.b < 0.2)
    }

    @Test func artworkViewNeverShowsPreviousURLWhenURLChanges() async throws {
        let size = CGSize(width: 60, height: 60)
        let firstURL = URL(string: "https://i.scdn.co/image/first-red")!
        let missingURL = URL(fileURLWithPath: "/nonexistent/artwork-cache-test-\(UUID().uuidString).jpg")
        let thirdURL = URL(string: "https://i.scdn.co/image/third-green")!
        let cache = ArtworkCache(thumbnailPixels: 180)
        cache.store(try Self.makeImage(width: 180, height: 180, red: 1, green: 0, blue: 0), for: firstURL)
        cache.store(try Self.makeImage(width: 180, height: 180, red: 0, green: 1, blue: 0), for: thirdURL)

        let window = Self.makeOffscreenWindow(size: size)
        defer { window.orderOut(nil) }

        func makeRoot(_ url: URL) -> some View {
            ArtworkView(url: url, cornerRadius: 0, cache: cache, tries: 1) {
                Color(red: 0, green: 0, blue: 1)
            }.frame(width: size.width, height: size.height)
        }

        let hosting = NSHostingView(rootView: makeRoot(firstURL))
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting
        try await Task.sleep(for: .milliseconds(50))

        // First URL is loaded into @State.
        let first = try Self.centerPixel(of: hosting, size: size)
        #expect(first.r > 0.8)

        // Switching to an uncached URL must immediately show the blue placeholder, not red.
        hosting.rootView = makeRoot(missingURL)
        let second = try Self.centerPixel(of: hosting, size: size)
        #expect(second.b > 0.8)
        #expect(second.r < 0.2)

        // Switching to another cached URL must immediately show green, not red or blue.
        hosting.rootView = makeRoot(thirdURL)
        let third = try Self.centerPixel(of: hosting, size: size)
        #expect(third.g > 0.8)
        #expect(third.g > third.r + 0.3)
        #expect(third.g > third.b + 0.3)
    }

    @Test func artworkBackdropFallsBackToLiveBlurWhenBlurredImageIsNil() throws {
        let size = CGSize(width: 120, height: 120)
        let cover = try Self.makeImage(width: 640, height: 640, red: 0.9, green: 0.1, blue: 0.1)
        let preBlurred = try Self.makeImage(width: 128, height: 128, red: 0.1, green: 0.9, blue: 0.1)
        let window = Self.makeOffscreenWindow(size: size)
        defer { window.orderOut(nil) }

        // nil blurredImage must draw the live-blurred cover (red), never the night mesh.
        let liveHosting = NSHostingView(rootView: ArtworkBackdrop(image: cover, brightness: 0.2, isShowing: false, blurredImage: nil)
            .frame(width: size.width, height: size.height))
        liveHosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = liveHosting
        let livePixel = try Self.centerPixel(of: liveHosting, size: size)
        #expect(livePixel.r > livePixel.b + 0.2)
        #expect(livePixel.r > livePixel.g + 0.2)

        // Non-nil blurredImage draws the supplied pre-blurred image (green) instead of the cover.
        let preHosting = NSHostingView(rootView: ArtworkBackdrop(image: cover, brightness: 0.2, isShowing: false, blurredImage: preBlurred)
            .frame(width: size.width, height: size.height))
        preHosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = preHosting
        let prePixel = try Self.centerPixel(of: preHosting, size: size)
        #expect(prePixel.g > prePixel.r + 0.2)
        #expect(prePixel.g > prePixel.b + 0.2)
    }
    #endif

    @Test func browseBackdropSigmaMatchesViewSizes() {
        let square = CGSize(width: 640, height: 640)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 420, height: 420)) == 18.25)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 390, height: 844)) == 9.0)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 669, height: 951)) == 8.0)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 900, height: 700)) == 8.5)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 1180, height: 820)) == 6.5)
        #expect(BrowseBackdropImage.sigma(forImageSize: square, viewSize: CGSize(width: 1800, height: 1100)) == 4.25)
    }

    @Test func browseBackdropImageRendersAndRejectsInvalidInput() async throws {
        let cg = try #require(Cover.make(side: 640) { context, side in
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.3, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        })
        let output = try #require(BrowseBackdropImage.make(from: cg, sigma: 8.0))
        #expect(output.width == Int(BrowseBackdropImage.targetLongEdge))
        #expect(output.height == Int(BrowseBackdropImage.targetLongEdge))
        #expect(BrowseBackdropImage.make(from: cg, sigma: 0) == nil)
        #expect(BrowseBackdropImage.make(from: cg, sigma: -2) == nil)

        let source = try Self.makeImage(width: 640, height: 640, red: 0.8, green: 0.3, blue: 0.2)
        let rendered = try #require(await BrowseBackdropImage.render(source, sigma: 6.5))
        #expect(rendered.size.width == BrowseBackdropImage.targetLongEdge)
        #expect(rendered.size.height == BrowseBackdropImage.targetLongEdge)
    }

    @Test func browseBackdropExtraShadeMeetsSecondaryTextContrast() {
        #expect(BrowseBackdrop.extraShade <= 0.36)
        for brightness in [0.35, 0.5, 0.8, 1.0] {
            let shade = BackdropShade.over(brightness: brightness, increasedContrast: false)
            for edge in [shade.top, shade.bottom] {
                let bg = ArtworkBrightness.gray(luminance: brightness) * (1 - edge) * (1 - BrowseBackdrop.extraShade)
                let fg = 0.65 + 0.35 * bg
                let contrast = (ArtworkBrightness.linear(fg) + 0.05) / (ArtworkBrightness.linear(bg) + 0.05)
                #expect(contrast >= 4.5)
            }
        }
    }
}
