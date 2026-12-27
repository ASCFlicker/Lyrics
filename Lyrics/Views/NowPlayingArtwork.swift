import SwiftUI

/// The playing song's album art for Now Playing, or a page's cover, and its colors.
///
/// Art that fails to load is asked for again for as long as its song plays: the iPhone's
/// player never leaves the screen's hierarchy, and songs from one album share their art, so
/// nothing else would.
@MainActor
@Observable
final class NowPlayingArtwork {
    private(set) var image: PlatformImage?
    /// `nil` without art.
    private(set) var ink: CoverInk?
    /// `nil` without art.
    private(set) var wash: CoverWash?

    /// How long the last song's art stays up while the next one's loads. Most art arrives
    /// sooner, so it goes straight from one to the other rather than by way of the placeholder.
    static let graceTime: Duration = .seconds(1.5)

    /// The art showing, or `nil` when there's none.
    private var shownURL: URL?
    /// Takes the last song's art down once its time is up. Kept from song to song, so skipping
    /// through several doesn't start it over each time.
    private var grace: Task<Void, Never>?
    private let fetch: @MainActor (URL) async -> PlatformImage?
    private let sleep: @MainActor (Duration) async -> Void

    init(
        fetch: @escaping @MainActor (URL) async -> PlatformImage? = { await ArtworkCache.shared.image(for: $0) },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.fetch = fetch
        self.sleep = sleep
    }

    /// Shows the art at `url` once it's here. Cancel it when the song's art changes. `standIn` is
    /// a smaller copy that's here already, for a page's colors, which need no better.
    func load(_ url: URL?, standIn: PlatformImage? = nil) async {
        guard let url else {
            show(nil)
            return
        }
        guard url != shownURL else {
            // Back to the song whose art is still up.
            endGrace()
            return
        }
        startGrace()
        let loaded = if let standIn { standIn } else {
            await ArtworkRetry.image(fetch: { await self.fetch(url) }, sleep: sleep) {
                // Don't leave the previous song's art up for this one.
                self.show(nil)
            }
        }
        guard let loaded else { return }
        let look = await CoverLook.measure(loaded)
        guard !Task.isCancelled else { return }
        show(loaded, from: url, look: look)
    }

    /// Shows a small copy of the art at `url` that's here already, at once, so that a page opens
    /// in its own colors.
    func show(_ standIn: PlatformImage, for url: URL) {
        guard url != shownURL, let artwork = standIn.artworkCGImage else { return }
        show(standIn, from: url, look: CoverLook(artwork))
    }

    /// Whether these are the colors of `track`'s cover, and not still the last song's.
    func isOf(_ track: Track) -> Bool { shownURL != nil && shownURL == track.artworkURL }

    private func show(_ image: PlatformImage?, from url: URL? = nil, look: CoverLook? = nil) {
        endGrace()
        self.image = image
        ink = look?.ink
        wash = look?.wash
        shownURL = url
    }

    private func startGrace() {
        guard image != nil, grace == nil else { return }
        grace = Task { [weak self, sleep] in
            await sleep(Self.graceTime)
            guard !Task.isCancelled else { return }
            self?.show(nil)
        }
    }

    private func endGrace() {
        grace?.cancel()
        grace = nil
    }
}

/// When album art that failed to load is asked for again.
enum ArtworkRetry {
    /// How often the browse screens' rows ask for art before settling for the placeholder. A few
    /// times only, since a whole list of them can fail together. The mini player, which is only
    /// one and stays up for whole albums, keeps asking.
    static let browseTries = 3

    /// How long to wait after `failures` tries in a row have failed: 3 seconds, then twice as
    /// long each time, up to the 30 seconds between tries that lyrics have too.
    static func delay(after failures: Int) -> Duration {
        .seconds(min(30, 3 * pow(2, Double(max(0, failures - 1)))))
    }

    /// What `fetch` gives once it gives an image, or `nil` when `tries` have failed or the task
    /// was cancelled. Runs `onFailure` after each failure.
    @MainActor
    static func image(
        tries: Int = .max,
        fetch: @MainActor () async -> PlatformImage?,
        sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        onFailure: @MainActor () -> Void = {}
    ) async -> PlatformImage? {
        var failures = 0
        while failures < tries {
            let image = await fetch()
            guard !Task.isCancelled else { return nil }
            if let image { return image }
            failures += 1
            onFailure()
            guard failures < tries else { break }
            await sleep(delay(after: failures))
            // A cancelled sleep returns at once, so this also keeps a cancelled load from spinning.
            guard !Task.isCancelled else { return nil }
        }
        return nil
    }
}

/// What a page takes from its cover besides the picture.
struct CoverLook: Equatable, Sendable {
    let ink: CoverInk
    let wash: CoverWash?

    /// `nil` if the cover can't be read.
    nonisolated init?(_ artwork: CGImage) {
        guard let pixels = ArtworkBrightness.pixels(of: artwork) else { return nil }
        ink = CoverInk.measure(pixels)
        wash = CoverWash(pixels, ink: ink)
    }

    /// Off the main thread, since it decodes the image.
    static func measure(_ image: PlatformImage) async -> CoverLook? {
        guard let artwork = image.artworkCGImage else { return nil }
        return await Task.detached(priority: .userInitiated) { CoverLook(artwork) }.value
    }
}

/// An album cover's pixels, and how much light is in them.
enum ArtworkBrightness {
    /// Not smaller, as shrinking a cover very far in one go can skip over detail.
    private static let side = 32

    /// The cover, shrunk to `side` by `side`, row by row, as sRGB from 0 to 1.
    static func pixels(of artwork: CGImage) -> [SIMD3<Double>]? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .high
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: pixels.count, by: 4).map {
            SIMD3(Double(pixels[$0]), Double(pixels[$0 + 1]), Double(pixels[$0 + 2])) / 255
        }
    }

    /// An sRGB component as an amount of light.
    static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    /// The gray, as an sRGB component, with this luminance: `linear` the other way.
    static func gray(luminance: Double) -> Double {
        luminance <= 0.0031308 ? luminance * 12.92 : 1.055 * pow(luminance, 1 / 2.4) - 0.055
    }
}

private extension PlatformImage {
    var artworkCGImage: CGImage? {
        #if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        cgImage
        #endif
    }
}

/// How dark the shade over the mesh is, at its top and bottom edges, as black's opacity. White
/// text goes over it.
struct BackdropShade {
    var top: Double
    var bottom: Double

    static let usual = BackdropShade(top: 0.25, bottom: 0.55)

    /// The opacity of the white text that's dimmed to stand back from the title, such as the
    /// artist's name: `usual`, or more with Increase Contrast.
    static func textOpacity(_ usual: Double, increasedContrast: Bool) -> Double {
        increasedContrast ? max(usual, 0.85) : usual
    }
}
