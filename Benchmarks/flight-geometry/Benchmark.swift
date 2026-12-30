import AppKit
import SwiftUI

@MainActor
enum Counts {
    static var all: [String: Int] = [:]
    static func add(_ name: String) { all[name, default: 0] += 1 }
}

@Observable
final class Model { var y: CGFloat = 0 }

/// Moves its content without evaluating it again, as scrolling does.
struct Mover<Content: View>: View {
    let model: Model
    @ViewBuilder let content: Content
    var body: some View { content.offset(y: model.y) }
}

/// The `@State` in `FlightEnd` alone: written with each move, and never read in the body.
struct StateOnly: View {
    @State private var place: CGRect?
    var body: some View {
        let _ = Counts.add("StateOnly")
        Color.clear.frame(width: 10, height: 10)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { place = $0; Counts.add("StateOnly writes") }
            .onAppear { if place != nil { Counts.add("StateOnly appears") } }
    }
}

struct Fixture: View {
    let flight: CoverFlight
    let model: Model
    let pull = NowPlayingPull()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Mover(model: model) {
                VStack {
                    Text("Six paper boats").lineFlightEnd(
                        .player, .init(text: "Six paper boats", size: 32, style: .title, weight: .semibold), in: .global
                    )
                    StateOnly()
                }
            }
            .padding(.top, 200)
            Text("Six paper boats").lineFlightEnd(
                .miniPlayer, .init(text: "Six paper boats", size: 14, style: .subheadline, weight: .semibold)
            )
            .padding(.top, 740)
            FlyingSong(flight: flight, pull: pull, image: nil, title: nil, artist: nil, isUp: true, screenHeight: 844) { _ in EmptyView() }
        }
        .frame(width: 390, height: 844, alignment: .topLeading)
        .environment(flight)
    }
}

@main
@MainActor
struct Benchmark {
    static func main() {
        let flight = CoverFlight(), model = Model(), owner = UUID()
        let bar = CGRect(x: 10, y: 730, width: 370, height: 60)
        flight.setMiniPlayer(bar, by: owner)
        for end in [CoverFlight.End.miniPlayer, .player] {
            flight.set(.init(frame: bar), of: .cover, at: end, by: owner)
        }
        // Never in a window.
        let host = NSHostingView(rootView: Fixture(flight: flight, model: model))
        host.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.002)
        }
        for _ in 0..<50 { settle() }
        precondition(flight.landed == .player && flight.ends(of: .line) != nil)

        let frames = 300
        let start = flight.ends(of: .line)!.player.frame.minY
        for round in 1...3 {
            Counts.all = [:]
            var cpu = 0.0
            for frame in 1...frames {
                let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                model.y = CGFloat(frame % 100)
                settle()
                cpu += Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1000
                precondition(abs(flight.ends(of: .line)!.player.frame.minY - start - model.y) < 0.6, "stale place")
            }
            let counts = Counts.all.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            print("round \(round), \(frames) moves at rest: \(counts); \(String(format: "%.1f", cpu / Double(frames))) µs CPU/move")
        }
    }
}
