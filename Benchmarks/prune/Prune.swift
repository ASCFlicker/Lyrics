// From the repo root, run on each revision with the same harness:
// swiftc -O Lyrics/Lyrics/{LyricLine,LyricsCache}.swift Benchmarks/prune/Prune.swift -o .build-prune
// ./.build-prune
import Foundation

// Only the Codable payload type is needed by LyricsCache.
enum NetEaseLyricsService {
    struct RomanizedLine: Codable {
        let key: String
        let romanized: String
    }
}

@main
struct Prune {
    static func main() async throws {
        for count in [500, 1_000, 2_000] {
            var samples = [Double]()
            for trial in 0...9 {
                let elapsed = try await firstWrite(count: count, seed: UInt64(trial))
                if trial > 0 { samples.append(elapsed) } // Discard one warm-up.
            }
            samples.sort()
            print("\(count) existing files, median \(samples[4]) ms, samples \(samples)")
        }
    }

    static func firstWrite(count: Int, seed: UInt64) async throws -> Double {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }

        let data = try JSONEncoder().encode(LyricsCache.Entry(lines: []))
        var state = seed
        for index in 0..<count {
            let url = directory.appending(path: "\(index).json")
            try data.write(to: url)
            // Repeatable pseudo-random modification dates, all older than the new write.
            state = state &* 6364136223846793005 &+ 1
            let date = Date(timeIntervalSince1970: Double(state >> 34))
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }

        let cache = LyricsCache(directory: directory)
        let start = DispatchTime.now()
        await cache.setLines([], for: "new")
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        let files = try fm.contentsOfDirectory(atPath: directory.path)
        precondition(files.count == 500 && files.contains("new.json"))
        return Double(elapsed) / 1_000_000
    }
}
