import Foundation
import Testing
@testable import Lyrics

struct LyricsCacheTests {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let old = Date(timeIntervalSince1970: 1_000_000)

    private func seed(_ count: Int) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(LyricsCache.Entry(lines: []))
        for index in 0..<count {
            let url = directory.appending(path: "\(index).json")
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
    }

    /// From before there was a limit.
    @Test func aFloodOfLinesSavedEarlierIsCutOff() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let flood = (0..<5_000).map { LyricLine(id: $0, time: 1, text: "a") }
        await LyricsCache(directory: directory).setLines(flood, for: "song")
        #expect(await LyricsCache(directory: directory).savedLines(for: "song")?.lines.count == LRCParser.maxLines)
    }

    @Test func firstWriteEvictsOldestIncludingLocalFilesAndClearsMemory() async throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: directory) }
        let local = "file:///Music/Local Song.mp3"
        await LyricsCache(directory: directory).setLines([], for: local)
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let hashed = try #require(files.first { $0.lastPathComponent.hasPrefix("file-") })
        try seed(500)

        let cache = LyricsCache(directory: directory)
        #expect(await cache.savedLines(for: local) != nil)
        #expect(await cache.savedLines(for: "1") != nil)
        // Backdate the local file after reading it so it is still in memory when evicted.
        for url in [hashed, directory.appending(path: "0.json")] {
            try fm.setAttributes([.modificationDate: old.addingTimeInterval(-60)], ofItemAtPath: url.path)
        }
        await cache.setLines([], for: "new")

        let remaining = try fm.contentsOfDirectory(atPath: directory.path)
        #expect(remaining.count == 500)
        #expect(!remaining.contains(hashed.lastPathComponent))
        #expect(!remaining.contains("0.json"))
        #expect(remaining.contains("1.json"))
        #expect(remaining.contains("new.json"))
        #expect(await cache.savedLines(for: local) == nil)

        // Pruning also invalidates cached copies of songs that survived on disk.
        try fm.removeItem(at: directory.appending(path: "1.json"))
        #expect(await cache.savedLines(for: "1") == nil)
    }

    @Test func firstWriteAtLimitDefersEvictionUntilNextLaunch() async throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: directory) }
        try seed(499)
        let cache = LyricsCache(directory: directory)
        await cache.setLines([], for: "first")
        #expect(try fm.contentsOfDirectory(atPath: directory.path).count == 500)
        await cache.setLines([], for: "second")
        #expect(try fm.contentsOfDirectory(atPath: directory.path).count == 501)

        await LyricsCache(directory: directory).setLines([], for: "third")
        let remaining = try fm.contentsOfDirectory(atPath: directory.path)
        #expect(remaining.count == 500)
        #expect(remaining.contains("first.json"))
        #expect(remaining.contains("second.json"))
        #expect(remaining.contains("third.json"))
    }
}
