import CoreGraphics
import Foundation
import Testing
@testable import Lyrics

/// Now Playing's album art: asked for again while it fails, and the last song's art doesn't
/// stay up under the next one's title.
@MainActor
@Suite("Now Playing's album art")
struct NowPlayingArtworkTests {
    private let first = URL(string: "https://i.scdn.co/image/first")!
    private let second = URL(string: "https://i.scdn.co/image/second")!

    /// Answers art requests and waits when the test says so, in place of the network and the clock.
    @MainActor
    private final class Stage {
        var answers: [PlatformImage?] = []
        private(set) var requests: [URL] = []
        private(set) var waits: [Duration] = []
        private var held: [CheckedContinuation<Void, Never>] = []
        private var sleeping: [(Duration, CheckedContinuation<Void, Never>)] = []
        /// Requests wait for `release` rather than answer at once.
        var holdsRequests = false

        func fetch(_ url: URL) async -> PlatformImage? {
            requests.append(url)
            if holdsRequests {
                await withCheckedContinuation { held.append($0) }
            }
            return answers.isEmpty ? nil : answers.removeFirst()
        }

        func sleep(_ duration: Duration) async {
            waits.append(duration)
            await withCheckedContinuation { sleeping.append((duration, $0)) }
        }

        func release() {
            let waiting = held
            held = []
            waiting.forEach { $0.resume() }
        }

        /// Ends every wait of this length.
        func pass(_ duration: Duration) {
            let done = sleeping.filter { $0.0 == duration }
            sleeping.removeAll { $0.0 == duration }
            done.forEach { $0.1.resume() }
        }

        func finish() {
            release()
            let waiting = sleeping
            sleeping = []
            waiting.forEach { $0.1.resume() }
        }
    }

    private func artwork(_ stage: Stage) -> NowPlayingArtwork {
        NowPlayingArtwork(fetch: { await stage.fetch($0) }, sleep: { await stage.sleep($0) })
    }

    private func image(gray: CGFloat = 0.5) throws -> PlatformImage {
        let cover = try #require(Cover.make { context, side in
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        })
        #if os(macOS)
        return PlatformImage(cgImage: cover, size: CGSize(width: cover.width, height: cover.height))
        #else
        return PlatformImage(cgImage: cover)
        #endif
    }

    @Test func artThatFailsIsAskedForAgain() async throws {
        let stage = Stage()
        let art = try image()
        stage.answers = [nil, nil, art]
        let artwork = artwork(stage)
        let load = Task { await artwork.load(first) }

        #expect(await waitUntil { stage.waits == [.seconds(3)] })
        #expect(artwork.image == nil)
        stage.pass(.seconds(3))
        #expect(await waitUntil { stage.waits == [.seconds(3), .seconds(6)] })
        stage.pass(.seconds(6))
        await load.value

        #expect(artwork.image === art)
        #expect(artwork.brightness != nil)
        #expect(stage.requests == [first, first, first])
    }

    @Test func waitsGrowUpToHalfAMinute() {
        #expect(ArtworkRetry.delay(after: 1) == .seconds(3))
        #expect(ArtworkRetry.delay(after: 2) == .seconds(6))
        #expect(ArtworkRetry.delay(after: 4) == .seconds(24))
        #expect(ArtworkRetry.delay(after: 5) == .seconds(30))
        #expect(ArtworkRetry.delay(after: 5000) == .seconds(30))
    }

    @Test func failingArtTakesTheLastSongsArtDown() async throws {
        let stage = Stage()
        stage.answers = [try image()]
        let artwork = artwork(stage)
        await artwork.load(first)
        #expect(artwork.image != nil)

        let load = Task { await artwork.load(second) }
        #expect(await waitUntil { artwork.image == nil })
        #expect(artwork.brightness == nil)
        load.cancel()
        stage.finish()
    }

    @Test func slowArtTakesTheLastSongsArtDownAfterAMoment() async throws {
        let stage = Stage()
        let old = try image(gray: 0.9), new = try image(gray: 0.1)
        stage.answers = [old, new]
        let artwork = artwork(stage)
        await artwork.load(first)

        stage.holdsRequests = true
        let load = Task { await artwork.load(second) }
        #expect(await waitUntil { stage.waits == [NowPlayingArtwork.graceTime] && stage.requests.count == 2 })
        // Still up for now, as most art arrives in time.
        #expect(artwork.image === old)

        stage.pass(NowPlayingArtwork.graceTime)
        #expect(await waitUntil { artwork.image == nil })

        // It still shows when it does arrive.
        stage.release()
        await load.value
        #expect(artwork.image === new)
        #expect(NowPlayingArtwork.graceTime >= .seconds(1) && NowPlayingArtwork.graceTime <= .seconds(2))
    }

    @Test func artThatArrivesInTimeReplacesTheLastDirectly() async throws {
        let stage = Stage()
        let new = try image()
        stage.answers = [try image(), new]
        let artwork = artwork(stage)
        await artwork.load(first)
        await artwork.load(second)
        #expect(artwork.image === new)

        // The wait that would have taken the old art down doesn't take this one.
        stage.pass(NowPlayingArtwork.graceTime)
        try await Task.sleep(for: .milliseconds(20))
        #expect(artwork.image === new)
    }

    @Test func skippingThroughSongsDoesntKeepOldArtUpLonger() async throws {
        let stage = Stage()
        stage.answers = [try image()]
        let artwork = artwork(stage)
        await artwork.load(first)

        stage.holdsRequests = true
        let skipped = Task { await artwork.load(second) }
        #expect(await waitUntil { stage.requests.count == 2 })
        skipped.cancel()
        let load = Task { await artwork.load(URL(string: "https://i.scdn.co/image/third")!) }
        #expect(await waitUntil { stage.requests.count == 3 })
        // One wait, from the first skip.
        #expect(stage.waits == [NowPlayingArtwork.graceTime])
        load.cancel()
        stage.finish()
    }

    @Test func anotherSongEndsTheRetries() async throws {
        let stage = Stage()
        let artwork = artwork(stage)
        let load = Task { await artwork.load(first) }
        #expect(await waitUntil { stage.waits.count == 1 })
        load.cancel()
        stage.finish()
        await load.value
        #expect(stage.requests == [first])
    }

    @Test func nothingPlayingClearsTheArt() async throws {
        let stage = Stage()
        stage.answers = [try image()]
        let artwork = artwork(stage)
        await artwork.load(first)
        await artwork.load(nil)
        #expect(artwork.image == nil)
        #expect(artwork.brightness == nil)
    }

    @Test func artAlreadyUpIsntLoadedAgain() async throws {
        let stage = Stage()
        stage.answers = [try image()]
        let artwork = artwork(stage)
        await artwork.load(first)
        await artwork.load(first)
        #expect(stage.requests == [first])
        #expect(artwork.image != nil)
    }

    /// The mini player shows one cover for a whole album, so it outlasts a longer dropout.
    @Test func theMiniPlayersArtComesBackAfterManyFailures() async throws {
        let cover = try image()
        var answers: [PlatformImage?] = [nil, nil, nil, nil, cover]
        let loaded = await ArtworkRetry.image(tries: .max, fetch: { answers.removeFirst() }, sleep: { _ in })
        #expect(loaded === cover)
        #expect(answers.isEmpty)
    }

    @Test func browseArtSettlesForThePlaceholderAfterAFewTries() async {
        let stage = Stage()
        var failures = 0
        let load = Task {
            await ArtworkRetry.image(
                tries: ArtworkRetry.browseTries,
                fetch: { await stage.fetch(first) },
                sleep: { await stage.sleep($0) },
                onFailure: { failures += 1 }
            )
        }
        #expect(await waitUntil { stage.waits.count == 1 })
        stage.pass(.seconds(3))
        #expect(await waitUntil { stage.waits.count == 2 })
        stage.pass(.seconds(6))
        let image = await load.value
        #expect(image == nil)
        #expect(stage.requests.count == 3)
        #expect(failures == 3)
    }
}

/// Made-up album covers.
enum Cover {
    static func make(side: Int = 640, _ draw: (CGContext, Int) -> Void) -> CGImage? {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        draw(context, side)
        return context.makeImage()
    }
}
