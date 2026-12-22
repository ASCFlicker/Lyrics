import SwiftUI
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

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shade = BackdropShade.over(brightness: brightness, increasedContrast: contrast == .increased)
        ZStack {
            if let image {
                Color.clear
                    .overlay {
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 60, opaque: true)
                            .saturation(1.4)
                            .scaleEffect(1.3)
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
struct ArtworkView: View {
    var image: PlatformImage?
    var url: URL?
    var cornerRadius: CGFloat = 12
    var hasShadow = true
    /// How often to ask for the art before settling for the placeholder.
    var tries = ArtworkRetry.browseTries
    /// Shown when there's no image: `music.note` for songs, `person.fill` for artists, and so on.
    var placeholderSymbol = "music.note"

    @State private var loaded: PlatformImage?

    init(image: PlatformImage?, cornerRadius: CGFloat = 12) {
        self.image = image
        self.cornerRadius = cornerRadius
    }

    init(
        url: URL?,
        cornerRadius: CGFloat = 6,
        hasShadow: Bool = false,
        placeholderSymbol: String = "music.note",
        tries: Int = ArtworkRetry.browseTries
    ) {
        self.url = url
        self.tries = tries
        self.cornerRadius = cornerRadius
        self.hasShadow = hasShadow
        self.placeholderSymbol = placeholderSymbol
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let shown = image ?? loaded {
                    Image(platformImage: shown)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.1))
                        .overlay {
                            Image(systemName: placeholderSymbol)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .shadow(color: .black.opacity(hasShadow ? 0.35 : 0), radius: 16, y: 8)
            .task(id: url) {
                guard let url else {
                    loaded = nil
                    return
                }
                if let cached = ArtworkCache.shared.cachedImage(for: url) {
                    loaded = cached
                    return
                }
                loaded = nil
                let image = await ArtworkRetry.image(tries: tries, fetch: {
                    await ArtworkCache.shared.image(for: url)
                })
                guard !Task.isCancelled else { return }
                loaded = image
            }
            .accessibilityHidden(true)
    }
}

/// Artwork loaded from Spotify's image CDN, kept in memory so scrolling back doesn't load it
/// again. The CDN isn't the Web API, so this doesn't count toward its rate limit.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()

    private let cache = NSCache<NSURL, PlatformImage>()
    /// Loads in flight, shared by every view showing the same URL.
    private var loads: [URL: Task<PlatformImage?, Never>] = [:]

    init() {
        cache.countLimit = 300
    }

    func cachedImage(for url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> PlatformImage? {
        if let cached = cachedImage(for: url) {
            return cached
        }
        if let load = loads[url] {
            return await load.value
        }
        let load = Task<PlatformImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return PlatformImage(data: data)
        }
        loads[url] = load
        let image = await load.value
        loads[url] = nil
        if let image {
            cache.setObject(image, forKey: url as NSURL)
        }
        return image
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
