import SwiftUI
import Synchronization
import Testing
@testable import Lyrics

@MainActor
struct CoverFlightTests {
    @Test func movingLineUsesCurrentWidthAndScale() {
        let flight = CoverFlight()
        var line = CoverFlight.Place.Line(text: "  波の  音 paper  ", size: 32, style: .title, weight: .semibold, width: 330)
        let words = flight.words(for: line)
        #expect(words.texts == ["波", "の", "音", "paper"])
        let single = words.places(within: .infinity, scale: 1)
        #expect(single.last?.row == 0)
        line.width = single[1].end
        line.color = .yellow
        let moved = flight.words(for: line)
        let rows = moved.places(within: line.width, scale: 1)
        #expect(rows.map(\.row) == [0, 0, 1, 2])
        let larger = moved.places(within: line.width, scale: 1.5)
        #expect(larger.map(\.row) == [0, 1, 2, 3])
        #expect(larger[1].x == 0)
        #expect(larger[0].end == single[0].end * 1.5)
    }

    @Test func changesToTheLineMatchFreshMeasurements() {
        let flight = CoverFlight()
        for line in [
            CoverFlight.Place.Line(text: "Café", size: 32, style: .title, weight: .semibold),
            .init(text: "Cafe\u{301}", size: 32, style: .title, weight: .semibold),
            .init(text: "星空 blue", size: 32, style: .title, weight: .semibold),
            .init(text: "星空 blue", size: 41, style: .title, weight: .semibold),
            .init(text: "星空 blue", size: 41, style: .largeTitle, weight: .bold),
            .init(text: "", size: 41, style: .largeTitle, weight: .bold)
        ] {
            let words = flight.words(for: line), fresh = CoverFlight.Words(line)
            #expect(words.texts.map { Array($0.utf8) } == fresh.texts.map { Array($0.utf8) })
            let actual = words.places(within: 100, scale: 1.2)
            let expected = fresh.places(within: 100, scale: 1.2)
            #expect(actual.elementsEqual(expected, by: ==))
        }
    }

    /// Both ends of a cover and of a line, on the screen, with the player up.
    private func flightAtRest(owner: UUID) -> CoverFlight {
        let flight = CoverFlight(), bar = CGRect(x: 10, y: 730, width: 370, height: 60)
        flight.setMiniPlayer(bar, by: owner)
        for end in [CoverFlight.End.miniPlayer, .player] { flight.set(.init(frame: bar), of: .cover, at: end, by: owner) }
        flight.set(place(y: 750), of: .line, at: .miniPlayer, by: owner)
        flight.set(place(y: 300), of: .line, at: .player, by: owner)
        flight.landed = .player
        return flight
    }

    private func place(y: CGFloat, text: String = "Paper boats") -> CoverFlight.Place {
        .init(
            frame: CGRect(x: 30, y: y, width: 300, height: 40),
            line: .init(text: text, size: 32, style: .title, weight: .semibold, width: 300)
        )
    }

    /// Whether `change` invalidates a view that reads the line's ends.
    private func announces(_ flight: CoverFlight, _ change: () -> Void) -> Bool {
        let announced = Mutex(false)
        withObservationTracking { _ = flight.ends(of: .line) } onChange: { announced.withLock { $0 = true } }
        change()
        return announced.withLock { $0 }
    }

    @Test func scrollingAtRestIsQuietButKeepsTheLatestPlace() {
        let owner = UUID(), flight = flightAtRest(owner: owner)
        #expect(!announces(flight) { flight.set(place(y: 280), of: .line, at: .player, by: owner) })
        // A pull or a tap reads it before anything is announced.
        #expect(flight.ends(of: .line)?.player.frame.minY == 280)
    }

    @Test func whetherTheLineCanFlyIsAnnouncedAtRest() {
        let owner = UUID(), flight = flightAtRest(owner: owner)
        #expect(announces(flight) { flight.set(place(y: -10), of: .line, at: .player, by: owner) })
        #expect(flight.ends(of: .line) == nil)
        #expect(!announces(flight) { flight.set(place(y: -20), of: .line, at: .player, by: owner) })
        #expect(announces(flight) { flight.set(place(y: 200), of: .line, at: .player, by: owner) })
        #expect(announces(flight) { flight.set(place(y: 200, text: "Next"), of: .line, at: .player, by: owner) })
        // Another view's end going away doesn't take this one's.
        #expect(!announces(flight) { flight.set(nil, of: .line, at: .player, by: UUID()) })
        #expect(announces(flight) { flight.set(nil, of: .line, at: .player, by: owner) })
        #expect(flight.ends(of: .line) == nil)
    }

    @Test func movesAreAnnouncedOnTheWay() {
        let owner = UUID(), flight = flightAtRest(owner: owner)
        flight.isMoving = true
        #expect(announces(flight) { flight.set(place(y: 290), of: .line, at: .player, by: owner) })
        flight.isMoving = false
        flight.landed = nil
        #expect(announces(flight) { flight.set(place(y: 295), of: .line, at: .player, by: owner) })
    }

    @Test func settingOffAnnouncesAQuietMove() {
        let owner = UUID()
        for setOff in [{ (flight: CoverFlight) in flight.isMoving = true }, { $0.landed = nil }] {
            let flight = flightAtRest(owner: owner)
            // `ends(of: .line)` doesn't read what sets off, so only the catch-up reaches it.
            flight.set(place(y: 280), of: .line, at: .player, by: owner)
            #expect(announces(flight) { setOff(flight) })
            #expect(flight.ends(of: .line)?.player.frame.minY == 280)
        }
    }

    @Test func movesAreAnnouncedWhileAQuoteIsCarried() {
        let owner = UUID(), flight = flightAtRest(owner: owner)
        let kept = KeptLine(
            [LyricLine(id: 0, time: 1, text: "Paper boats")],
            of: Track(id: "tr1", name: "Porch Light", durationMs: 1000, artists: [Artist(name: "The Made Ups")], album: Album(name: "Album", images: [])),
            ink: nil
        )
        flight.quotes[kept.id] = .init(id: kept.id, text: "Paper boats", color: .white, size: 40, frame: .init(x: 20, y: 100, width: 300, height: 50))
        flight.landed = .miniPlayer
        flight.set(place(y: 260), of: .line, at: .player, by: owner)
        #expect(announces(flight) { flight.carry(kept) })
        #expect(flight.quoteEnd?.frame.minY == 260)
        #expect(announces(flight) { flight.set(place(y: 240), of: .line, at: .player, by: owner) })
        #expect(flight.quoteEnd?.frame.minY == 240)
        flight.putDownQuote()
        #expect(!announces(flight) { flight.set(place(y: 230), of: .line, at: .player, by: owner) })
    }

    // TEST_RUNNER_FLIGHT_BENCHMARK=1 xcodebuild test -scheme Lyrics -configuration Release
    // -destination 'platform=macOS' -only-testing:LyricsTests/CoverFlightTests ENABLE_TESTABILITY=YES
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FLIGHT_BENCHMARK"] == "1"))
    func movingLyric() {
        let flight = CoverFlight(), owner = UUID()
        let bar = CGRect(x: 10, y: 730, width: 370, height: 60)
        flight.setMiniPlayer(bar, by: owner)
        for end in [CoverFlight.End.miniPlayer, .player] {
            flight.set(.init(frame: bar), of: .cover, at: end, by: owner)
        }
        let lyric = FlyingSong<EmptyView>.FlyingLyric(flight: flight, bar: bar, isUp: true, playerY: 0, screenHeight: 844)
        for (name, text) in [
            ("normal", "Six paper boats line up along the windowsill"),
            ("CJK", "青い紙の船が窓辺に並ぶ"),
            ("stress", String(repeating: "青い紙の船が窓辺に並ぶ ", count: 8))
        ] {
            let small = CoverFlight.Place.Line(text: text, size: 14, style: .subheadline, weight: .semibold)
            flight.set(.init(frame: bar, line: small), of: .line, at: .miniPlayer, by: owner)
            let positions = (0..<60).map { step in
                let width: CGFloat = step < 30 ? 330 : 280
                let line = CoverFlight.Place.Line(text: text, size: 32, style: .title, weight: .semibold, width: width)
                return CoverFlight.Place(frame: CGRect(x: 30, y: 300 + CGFloat(step), width: width, height: 78), line: line)
            }
            // Force one parent body evaluation per changed endpoint. No layout or drawing.
            var samples: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                for position in positions {
                    flight.set(position, of: .line, at: .player, by: owner)
                    consume(lyric.body)
                }
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(positions.count) / 1000)
            }
            print("Flight \(name) median µs/position", samples.dropFirst().sorted()[4])
        }
    }

    @inline(never) private func consume<T>(_ value: T) { withExtendedLifetime(value) {} }
}
