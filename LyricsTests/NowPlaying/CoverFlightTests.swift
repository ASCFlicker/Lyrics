import SwiftUI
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
