import CoreGraphics
import Foundation

/// What both floating windows (the iPhone's Picture in Picture and the Mac's mini-window) need
/// from the app: the frame for the moment, and backgrounds made from album art.
@MainActor
final class LyricsPiPSource {
    static let shared = LyricsPiPSource()

    private let coordinator = PlaybackCoordinator.shared
    /// Backgrounds made from album art, by art URL, for the last few songs.
    private var backdrops: [URL: CGImage] = [:]
    private var backdropOrder: [URL] = []
    private var backdropLoads: Set<URL> = []
    /// Art that failed, so it isn't asked for again on every tick.
    private var failedBackdrops = BackdropRetry()

    /// The frame for the song and line playing now, with up to `laterLines` lines after the
    /// next one.
    func currentFrame(laterLines: Int = 0) -> LyricsPiPFrame {
        let showRomanization = UserDefaults.standard.object(forKey: "showRomanization") as? Bool ?? true
        var frame = LyricsPiPFrame.make(
            track: coordinator.track,
            lines: coordinator.lines,
            current: coordinator.current,
            instrumentalBreak: coordinator.instrumentalBreak,
            progressMs: coordinator.clock.progressMs,
            isPlaying: coordinator.isPlaying,
            romanizedLines: showRomanization ? coordinator.romanizedLines : [:],
            translatedLines: LyricsPiPTranslations.shared.lines(),
            lyricsStatus: coordinator.lyricsStatus,
            playerStatus: coordinator.playerStatus,
            laterLines: laterLines
        )
        #if DEBUG
        // The demo song has no art; `-PiPDemoArtwork <image file>` lends it some.
        if frame.artworkURL == nil, !frame.title.isEmpty, let path = UserDefaults.standard.string(forKey: "PiPDemoArtwork") {
            frame.artworkURL = URL(fileURLWithPath: path)
        }
        #endif
        return frame
    }

    /// What the animator should aim for now: the frame, with its background once it's made.
    /// Starts making the background if it isn't yet; a later call picks it up and fades it in.
    func target(laterLines: Int = 0) -> LyricsPiPAnimator.Shown {
        let frame = currentFrame(laterLines: laterLines)
        let backdropURL = frame.artworkURL.flatMap { backdrops[$0] != nil ? $0 : nil }
        if let url = frame.artworkURL, backdropURL == nil {
            loadBackdrop(url)
        }
        return .init(frame: frame, backdrop: backdropURL)
    }

    func backdrop(for url: URL?) -> CGImage? {
        url.flatMap { backdrops[$0] }
    }

    private func loadBackdrop(_ url: URL) {
        guard !backdropLoads.contains(url), failedBackdrops.mayLoad(url, at: Date()) else { return }
        backdropLoads.insert(url)
        Task {
            let image: PlatformImage?
            if url.isFileURL {
                image = PlatformImage(contentsOfFile: url.path)
            } else {
                image = await ArtworkCache.shared.image(for: url)
            }
            let artwork = image?.pipCGImage
            let backdrop = await Task.detached(priority: .utility) {
                artwork.flatMap(LyricsPiPBackdrop.make)
            }.value
            backdropLoads.remove(url)
            guard let backdrop else {
                failedBackdrops.failed(url, at: Date())
                return
            }
            failedBackdrops.loaded(url)
            backdrops[url] = backdrop
            backdropOrder.append(url)
            if backdropOrder.count > 4 {
                backdrops[backdropOrder.removeFirst()] = nil
            }
        }
    }
}

/// When album art that failed to load may be tried again. The floating windows ask for their
/// background on every tick (at least 5 times a second), so without this, art that can't load
/// (offline, a CDN error) would be requested that often for as long as the window is up.
struct BackdropRetry {
    /// How long to wait before trying failed art again.
    static let delay: TimeInterval = 30

    private var failures: [URL: Date] = [:]

    func mayLoad(_ url: URL, at now: Date) -> Bool {
        guard let failed = failures[url] else { return true }
        return now.timeIntervalSince(failed) >= Self.delay
    }

    mutating func failed(_ url: URL, at now: Date) {
        // Failures old enough to try again needn't be kept.
        failures = failures.filter { now.timeIntervalSince($0.value) < Self.delay }
        failures[url] = now
    }

    mutating func loaded(_ url: URL) {
        failures[url] = nil
    }
}

private extension PlatformImage {
    var pipCGImage: CGImage? {
        #if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        cgImage
        #endif
    }
}
