
import Combine

// Synchronous @MainActor run. No load task can start before reset cancels it.
@MainActor final class PlaybackCoordinator: ObservableObject {
    static let shared = PlaybackCoordinator()
    struct Track { let id: String }
    @Published var track: Track? = Track(id: "synthetic")
    @Published var lines: [LyricLine] = []
    @Published var lineLanguages: [Int: NLLanguage] = [:]
}

actor LyricsCache {
    static let shared = LyricsCache()
    func translations(for: String, key: String) -> [String: String] { fatalError() }
    func addTranslations(_ lines: [String: String], for: String, key: String) { fatalError() }
}

@main
struct Benchmark {
    @MainActor static func main() {
        for count in [80, 1000] {
            LyricsPiPTranslations().run(count)
        }
    }
}

extension LyricsPiPTranslations {
    fileprivate func run(_ count: Int) {
        coordinator.lines = (0..<count).map { LyricLine(id: $0, time: Double($0), text: "Synthetic line \($0)") }
        coordinator.lineLanguages = Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, .french) })
        precondition(lines().isEmpty)
        let request = loaded!
        saved = Dictionary(uniqueKeysWithValues: (0..<(count * 3 / 4)).map { ($0, "Saved translation \($0)") })
        let updates = ["A", "BB"].map { label in
            TranslatedLyrics(trackID: request.trackID, lines: Dictionary(uniqueKeysWithValues:
                (count / 2..<count).map { ($0, "Live translation \(label) \($0)") }), input: request)
        }
        publish(updates[0])
        let first = lines()
        precondition(first.count == count && first[0] == saved[0] && first[count / 2] == updates[0].lines[count / 2])
        for interval in [0, 10, 1] {
            let iterations = count == 80 ? 10_000 : 2_000
            var samples: [Double] = []
            var checksum = 0
            for _ in 0..<8 {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                for i in 0..<iterations {
                    if interval > 0 && i % interval == 0 { publish(updates[(i / interval) % 2]) }
                    let result = lines()
                    checksum &+= result.count + result[i % count]!.utf8.count
                }
                samples.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / Double(iterations))
            }
            let median = samples.dropFirst().sorted()[3]
            print("\(count) lines, publish interval \(interval) (0 = steady): \(Int(median.rounded())) CPU ns/frame, checksum \(checksum)")
        }
        // Exercise cache invalidation on the same instance, outside the timed loops.
        precondition(lines()[count / 2] == updates[1].lines[count / 2])
        saved = [0: "replacement"]
        precondition(lines()[0] == "replacement" && lines()[1] == nil)
        let pending = loading!
        setNowPlayingVisible(true)
        setNowPlayingVisible(false)
        precondition(lines()[0] == "replacement" && pending.isCancelled)
        coordinator.lineLanguages[0] = .japanese
        precondition(lines().isEmpty)
        saved = [0: "new language"]
        precondition(lines() == saved)
        publish(updates[0])
        precondition(lines() == saved)
        coordinator.lineLanguages = request.languages
        precondition(lines() == updates[0].lines)
        coordinator.lines[0] = LyricLine(id: 0, time: 0, text: "Changed line")
        precondition(lines().isEmpty)
        coordinator.lines = request.lines
        precondition(lines() == updates[0].lines)
        saved = [0: "discard on reset"]
        precondition(lines()[0] != nil)
        let current = loading!
        coordinator.lines = []
        precondition(lines().isEmpty && current.isCancelled)
        coordinator.lines = request.lines
        precondition(lines() == updates[0].lines)
        reset()
    }
}
