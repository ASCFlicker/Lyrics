import CoreImage
import SwiftUI
import ImageIO
#if os(macOS)
import AppKit

/// Album art as the platform decodes it.
typealias PlatformImage = NSImage
#else
import UIKit

/// Album art as the platform decodes it.
typealias PlatformImage = UIImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Slowly drifting mesh gradient, used behind the login screen and when there is no artwork.
struct MeshBackdrop: View {
    var colors: [Color] = MeshBackdrop.night
    /// On screen. The iPhone's player stays in place below it while it's down.
    var isShowing = true

    static let night: [Color] = [
        Color(red: 0.10, green: 0.07, blue: 0.22), Color(red: 0.20, green: 0.10, blue: 0.35), Color(red: 0.06, green: 0.10, blue: 0.24),
        Color(red: 0.12, green: 0.18, blue: 0.40), Color(red: 0.32, green: 0.16, blue: 0.45), Color(red: 0.08, green: 0.22, blue: 0.36),
        Color(red: 0.04, green: 0.05, blue: 0.12), Color(red: 0.10, green: 0.08, blue: 0.20), Color(red: 0.03, green: 0.06, blue: 0.14)
    ]

    static let spotify: [Color] = [
        Color(red: 0.02, green: 0.12, blue: 0.08), Color(red: 0.05, green: 0.30, blue: 0.16), Color(red: 0.03, green: 0.10, blue: 0.12),
        Color(red: 0.06, green: 0.22, blue: 0.20), Color(red: 0.11, green: 0.55, blue: 0.28), Color(red: 0.04, green: 0.20, blue: 0.24),
        Color(red: 0.01, green: 0.04, blue: 0.04), Color(red: 0.03, green: 0.12, blue: 0.08), Color(red: 0.01, green: 0.05, blue: 0.06)
    ]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(
            minimumInterval: 1.0 / 30,
            paused: Self.isPaused(reduceMotion: reduceMotion, isShowing: isShowing)
        )) { context in
            MeshGradient(
                width: 3,
                height: 3,
                points: points(at: context.date.timeIntervalSinceReferenceDate),
                colors: colors
            )
        }
        .ignoresSafeArea()
    }

    /// Holds still with Reduce Motion on, and out of sight, where drawing it would only use power.
    static func isPaused(reduceMotion: Bool, isShowing: Bool) -> Bool {
        reduceMotion || !isShowing
    }

    private func points(at time: TimeInterval) -> [SIMD2<Float>] {
        let a = Float(sin(time * 0.35)) * 0.12
        let b = Float(cos(time * 0.27)) * 0.12
        return [
            [0, 0], [0.5 + b, 0], [1, 0],
            [0, 0.5 + a], [0.5 + b, 0.5 - a], [1, 0.5 - b],
            [0, 1], [0.5 - a, 1], [1, 1]
        ]
    }
}

/// Blurred album art behind Now Playing; falls back to the mesh when there is no artwork.
struct ArtworkBackdrop: View {
    let image: PlatformImage?
    /// How bright the art is, from `ArtworkBrightness`; bright art gets a darker shade.
    var brightness: Double? = nil
    /// On screen, rather than down with the iPhone's player.
    var isShowing = true
    /// Optional pre-blurred copy of `image` for browse screens; `nil` draws the live 60 pt blur.
    var blurredImage: PlatformImage? = nil

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shade = BackdropShade.over(brightness: brightness, increasedContrast: contrast == .increased)
        ZStack {
            if let image {
                Color.clear
                    .overlay {
                        if let blurredImage {
                            Image(platformImage: blurredImage)
                                .resizable()
                                .scaledToFill()
                                .scaleEffect(1.3)
                        } else {
                            Image(platformImage: image)
                                .resizable()
                                .scaledToFill()
                                .blur(radius: 60, opaque: true)
                                .saturation(1.4)
                                .scaleEffect(1.3)
                        }
                    }
                    .clipped()
                    .id(image)
                    .transition(.opacity)
            } else {
                MeshBackdrop(isShowing: isShowing)
                    .transition(.opacity)
            }

            // Keeps white lyrics legible on bright covers.
            BackdropShadeView(top: shade.top, bottom: shade.bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: image)
    }
}

/// Renders a small sRGB pre-blurred backdrop matching `ArtworkBackdrop`'s live 60 pt blur and
/// 1.4 saturation for any view size, so scrolling browse screens don't re-blur every frame.
enum BrowseBackdropImage {
    static let targetLongEdge: CGFloat = 128
    static let defaultSigma: Double = 8.0
    static let blurRadius: CGFloat = 60
    static let saturation: Double = 1.4
    static let minimumSigma: Double = 1.0
    static let maximumSigma: Double = 40.0

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    // sRGB working space matches SwiftUI's live blur color math (linear Core Image shifts colors).
    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: sRGB
    ])

    /// Quantized Gaussian sigma in `targetLongEdge` pixels matching `.blur(radius: 60)` on a
    /// `.scaledToFill()` cover drawn inside `viewSize`.
    static func sigma(forImageSize imageSize: CGSize, viewSize: CGSize) -> Double {
        guard imageSize.width > 0, imageSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else {
            return defaultSigma
        }
        let fillScale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let drawnLongEdge = max(imageSize.width, imageSize.height) * fillScale
        let raw = Double((blurRadius / drawnLongEdge) * targetLongEdge)
        // Quarter-sigma steps stay within a few 8-bit levels across phones, iPad, Duo, and Mac.
        let quantized = (raw * 4).rounded() / 4
        return min(maximumSigma, max(minimumSigma, quantized))
    }

    static func sigma(for image: PlatformImage?, in viewSize: CGSize) -> Double {
        let imageSize: CGSize
        if let cg = cgImage(from: image), cg.width > 0, cg.height > 0 {
            imageSize = CGSize(width: cg.width, height: cg.height)
        } else if let size = image?.size, size.width > 0, size.height > 0 {
            imageSize = size
        } else {
            imageSize = CGSize(width: 1, height: 1)
        }
        return sigma(forImageSize: imageSize, viewSize: viewSize)
    }

    @MainActor
    static func render(_ image: PlatformImage, sigma: Double) async -> PlatformImage? {
        guard let cg = cgImage(from: image) else { return nil }
        let blurred = await makeOffMain(from: cg, sigma: sigma)
        guard !Task.isCancelled, let blurred else { return nil }
        #if os(macOS)
        return NSImage(cgImage: blurred, size: CGSize(width: blurred.width, height: blurred.height))
        #else
        return UIImage(cgImage: blurred)
        #endif
    }

    @concurrent
    private static func makeOffMain(from artwork: CGImage, sigma: Double) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return make(from: artwork, sigma: sigma)
    }

    static func make(from artwork: CGImage, sigma: Double = defaultSigma) -> CGImage? {
        guard artwork.width > 0, artwork.height > 0, sigma > 0 else { return nil }
        let input = CIImage(cgImage: artwork)
        let scale = targetLongEdge / max(input.extent.width, input.extent.height)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: small.extent)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
        return context.createCGImage(blurred, from: small.extent, format: .RGBA8, colorSpace: sRGB)
    }

    private static func cgImage(from image: PlatformImage?) -> CGImage? {
        guard let image else { return nil }
        #if os(macOS)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return image.cgImage
        #endif
    }
}

/// Draws a `BackdropShade`. Animatable, so it darkens along with the art fading in.
@Animatable
private struct BackdropShadeView: View {
    var top: Double
    var bottom: Double

    var body: some View {
        LinearGradient(
            colors: [.black.opacity(top), .black.opacity(bottom)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Square artwork, or a placeholder symbol. Give it an image already loaded (Now Playing) or a
/// URL, which it loads through `ArtworkCache` (browse rows and headers).
struct ArtworkView<Placeholder: View>: View {
    var image: PlatformImage?
    var url: URL?
    var cornerRadius: CGFloat
    var hasShadow = true
    /// How often to ask for the art before settling for the placeholder.
    var tries = ArtworkRetry.browseTries
    private var cache: ArtworkCache?
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loaded: LoadedImage?

    private struct LoadedImage {
        let url: URL
        let image: PlatformImage
    }

    private var resolvedCache: ArtworkCache {
        cache ?? .shared
    }

    init(image: PlatformImage?, cornerRadius: CGFloat = PlayerStyle.coverRadius) where Placeholder == ArtworkPlaceholder {
        self.image = image
        self.cornerRadius = cornerRadius
        placeholder = { ArtworkPlaceholder(symbol: "music.note") }
    }

    init(
        url: URL?,
        cornerRadius: CGFloat = 6,
        hasShadow: Bool = false,
        placeholderSymbol: String = "music.note",
        tries: Int = ArtworkRetry.browseTries
    ) where Placeholder == ArtworkPlaceholder {
        self.init(url: url, cornerRadius: cornerRadius, hasShadow: hasShadow, tries: tries) {
            ArtworkPlaceholder(symbol: placeholderSymbol)
        }
    }

    init(
        url: URL?,
        cornerRadius: CGFloat,
        hasShadow: Bool = false,
        cache: ArtworkCache? = nil,
        tries: Int = ArtworkRetry.browseTries,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.tries = tries
        self.cornerRadius = cornerRadius
        self.hasShadow = hasShadow
        self.cache = cache
        self.placeholder = placeholder
    }

    var body: some View {
        let cache = resolvedCache
        let loadedForURL = loaded?.url == url ? loaded?.image : nil
        // Read the cache synchronously so returning rows show cached art on frame 1 instead of
        // flashing the placeholder until `.task` runs. Never show a previous URL's image.
        let shown = image ?? loadedForURL ?? url.flatMap(cache.cachedImage(for:))
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let shown {
                    Image(platformImage: shown)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder()
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .shadow(color: .black.opacity(hasShadow ? 0.35 : 0), radius: 16, y: 8)
            .task(id: url) {
                guard let url else {
                    loaded = nil
                    return
                }
                if let cached = cache.cachedImage(for: url) {
                    loaded = LoadedImage(url: url, image: cached)
                    return
                }
                loaded = nil
                let image = await ArtworkRetry.image(tries: tries, fetch: {
                    await cache.image(for: url)
                })
                guard !Task.isCancelled else { return }
                loaded = image.map { LoadedImage(url: url, image: $0) }
            }
            .accessibilityHidden(true)
    }
}

struct ArtworkPlaceholder: View {
    let symbol: String

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.1))
            .overlay {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
    }
}

/// Artwork loaded from Spotify's image CDN, kept in memory so scrolling back doesn't load it
/// again. The CDN isn't the Web API, so this doesn't count toward its rate limit.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    /// Song, episode and search rows use one cache for their 44 pt thumbnails.
    static let rowThumbnails = ArtworkCache(thumbnailPixels: Int(PlayerStyle.rowArtworkSide * 3))

    nonisolated static let defaultCountLimit = 300
    /// 96 MiB holds ~61 full 640×640 RGBA covers (~1.56 MiB each) or ~279 300×300 covers,
    /// bounding memory without evicting Now Playing or recent browse covers.
    nonisolated static let defaultSharedCostLimit = 96 * 1024 * 1024

    private let cache = NSCache<NSURL, PlatformImage>()
    private let thumbnailPixels: Int?
    /// Loads in flight, shared by every view showing the same URL.
    private var loads: [URL: Task<(image: PlatformImage, cost: Int)?, Never>] = [:]

    var countLimit: Int { cache.countLimit }
    var totalCostLimit: Int { cache.totalCostLimit }

    /// A separate cache per resolution keeps thumbnails out of the full-size player,
    /// even when both are waiting on the same URL.
    init(thumbnailPixels: Int? = nil, countLimit: Int = defaultCountLimit, totalCostLimit: Int? = nil) {
        self.thumbnailPixels = thumbnailPixels
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit ?? Self.defaultTotalCostLimit(thumbnailPixels: thumbnailPixels, countLimit: countLimit)
    }

    /// Budgets square RGBA thumbnails for `countLimit` entries with ~25% headroom for non-square
    /// covers (rounded up to 4 MiB): 132 px -> 28 MiB, 180 px -> 48 MiB; shared -> 96 MiB.
    nonisolated static func defaultTotalCostLimit(thumbnailPixels: Int?, countLimit: Int = defaultCountLimit) -> Int {
        guard let thumbnailPixels, thumbnailPixels > 0 else {
            return defaultSharedCostLimit
        }
        let squareBytes = thumbnailPixels * thumbnailPixels * 4
        let raw = Int(Double(countLimit * squareBytes) * 1.25)
        let step = 4 * 1024 * 1024
        return max(step, ((raw + step - 1) / step) * step)
    }

    /// Decoded RGBA byte size for `NSCache` cost accounting.
    static func imageCost(_ image: PlatformImage) -> Int {
        #if os(macOS)
        if let bitmap = image.representations.first as? NSBitmapImageRep,
           bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 {
            return max(1, bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(ceil(image.size.width)) * Int(ceil(image.size.height)) * 4)
        #else
        if let cg = image.cgImage {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(ceil(image.size.width * image.scale)) * Int(ceil(image.size.height * image.scale)) * 4)
        #endif
    }

    func cachedImage(for url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: PlatformImage, for url: URL, cost: Int? = nil) {
        cache.setObject(image, forKey: url as NSURL, cost: cost ?? Self.imageCost(image))
    }

    func image(for url: URL) async -> PlatformImage? {
        if let cached = cachedImage(for: url) {
            return cached
        }
        if let load = loads[url] {
            return await load.value?.image
        }
        let load = Task<(image: PlatformImage, cost: Int)?, Never> { [thumbnailPixels] in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            guard let thumbnailPixels else {
                guard let image = PlatformImage(data: data) else { return nil }
                return (image, Self.imageCost(image))
            }
            guard let cgImage = await Self.thumbnail(data, pixels: thumbnailPixels) else { return nil }
            let cost = max(1, cgImage.bytesPerRow * cgImage.height)
            #if os(macOS)
            return (NSImage(cgImage: cgImage, size: .zero), cost)
            #else
            return (UIImage(cgImage: cgImage), cost)
            #endif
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

    /// Decode off the main actor before a scrolling row needs to draw. ImageIO limits the
    /// long edge, so leave enough pixels on the short edge for square aspect-fill.
    @concurrent
    static func thumbnail(_ data: Data, pixels: Int) async -> CGImage? {
        guard pixels > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) > 0 else { return nil }
        let long = max(width, height)
        let scale = min(1, Double(pixels) / Double(min(width, height)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(Double(long) * scale))
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension EnvironmentValues {
    #if os(macOS)
    /// A Mac window big enough for the iPad's arrangements, set by `NowPlayingView` from the
    /// window's size. Smaller windows get the iPhone's.
    @Entry var isLargeLayout = true
    #else
    /// Full-screen iPad: both size classes regular. iPhones (even Pro Max in landscape) and
    /// narrow iPad split views are compact in at least one direction and keep the phone layout.
    var isLargeLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }
    #endif
}
