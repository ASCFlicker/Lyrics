import SwiftUI

/// The playing song's album art for Now Playing, and how bright it is, which decides how much
/// `ArtworkBackdrop` darkens it.
///
/// Art that fails to load is asked for again for as long as its song plays: the iPhone's
/// player never leaves the screen's hierarchy, and songs from one album share their art, so
/// nothing else would.
@MainActor
@Observable
final class NowPlayingArtwork {
    private(set) var image: PlatformImage?
    /// See `ArtworkBrightness`; `nil` without art.
    private(set) var brightness: Double?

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

    /// Shows the art at `url` once it's here. Cancel it when the song's art changes.
    func load(_ url: URL?) async {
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
        let loaded = await ArtworkRetry.image(fetch: { await self.fetch(url) }, sleep: sleep) {
            // Don't leave the previous song's art up for this one.
            self.show(nil)
        }
        guard let loaded else { return }
        let brightness = await ArtworkBrightness.measure(loaded)
        guard !Task.isCancelled else { return }
        show(loaded, from: url, brightness: brightness)
    }

    private func show(_ image: PlatformImage?, from url: URL? = nil, brightness: Double? = nil) {
        endGrace()
        self.image = image
        self.brightness = brightness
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

/// How bright the bright part of an album cover is, as a relative luminance: 0 for black and 1
/// for white, on the scale contrast ratios are worked out from. An average over the whole cover
/// would miss one that's half white, whose white half can be right behind the title.
enum ArtworkBrightness {
    /// The cover is measured in this many squares a side, each about as large as what the
    /// backdrop's blur mixes together.
    static let squares = 8
    /// The bright part is this share of the squares, the brightest ones.
    static let brightShare = 0.25

    /// Measured off the main thread, since it decodes the image. `nil` if it can't be read.
    static func measure(_ image: PlatformImage) async -> Double? {
        guard let artwork = image.artworkCGImage else { return nil }
        return await Task.detached(priority: .userInitiated) { measure(artwork) }.value
    }

    static func measure(_ artwork: CGImage) -> Double? {
        // Drawn four times finer than needed and then averaged, as shrinking a cover this far
        // in one go can skip over detail.
        let side = squares * 4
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

        var luminances: [Double] = []
        for row in 0..<squares {
            for column in 0..<squares {
                var sums = (red: 0.0, green: 0.0, blue: 0.0)
                for y in row * 4..<(row + 1) * 4 {
                    for x in column * 4..<(column + 1) * 4 {
                        let pixel = (y * side + x) * 4
                        sums.red += Double(pixels[pixel])
                        sums.green += Double(pixels[pixel + 1])
                        sums.blue += Double(pixels[pixel + 2])
                    }
                }
                let scale = 1.0 / (16 * 255)
                luminances.append(luminance(red: sums.red * scale, green: sums.green * scale, blue: sums.blue * scale))
            }
        }
        return brightPart(of: luminances)
    }

    /// The average of the brightest `brightShare` of `luminances`.
    static func brightPart(of luminances: [Double]) -> Double {
        guard !luminances.isEmpty else { return 0 }
        let count = max(1, Int((Double(luminances.count) * brightShare).rounded()))
        return luminances.sorted(by: >).prefix(count).reduce(0, +) / Double(count)
    }

    /// The relative luminance of an sRGB color, its components from 0 to 1.
    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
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

/// How dark the shade over the blurred album art is, at its top and bottom edges, as black's
/// opacity. White titles and lyrics go over it, so a bright cover gets a darker one.
struct BackdropShade: Equatable {
    var top: Double
    var bottom: Double

    /// Over most covers, and over the mesh when there's no art.
    static let usual = BackdropShade(top: 0.25, bottom: 0.55)

    /// The least contrast white text keeps with the bright part of the art: what the Web
    /// Content Accessibility Guidelines ask for body text, and with Increase Contrast, their
    /// stricter level.
    static func minimumContrast(increased: Bool) -> Double {
        increased ? 7 : 4.5
    }

    /// The shade over art this bright (see `ArtworkBrightness`): the usual one, except where
    /// that would leave white text short of its contrast.
    static func over(brightness: Double?, increasedContrast: Bool) -> BackdropShade {
        guard let brightness, brightness > 0 else { return usual }
        // The brightest the backdrop may be behind white text, whose own luminance is 1.
        let brightest = 1.05 / minimumContrast(increased: increasedContrast) - 0.05
        let needed = 1 - ArtworkBrightness.gray(luminance: brightest) / ArtworkBrightness.gray(luminance: brightness)
        return BackdropShade(top: max(usual.top, needed), bottom: max(usual.bottom, needed))
    }

    /// The opacity of the white text that's dimmed to stand back from the title, such as the
    /// artist's name: `usual`, or more with Increase Contrast.
    static func textOpacity(_ usual: Double, increasedContrast: Bool) -> Double {
        increasedContrast ? max(usual, 0.85) : usual
    }
}
