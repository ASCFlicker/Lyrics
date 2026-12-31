import Foundation
import Testing
@testable import Lyrics

@Suite("Lyrics service and NetEase matching")
struct LyricsSweepTests {
    private struct Harness {
        static let get = "/api/get"
        static let search = "/api/search"

        let stub = StubSpotify()
        let store: LyricsCache
        let service: LyricsService
        let directory: URL

        init() {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "LyricsSweepTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = LyricsCache(directory: directory)
            service = LyricsService(session: stub.session, store: store)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: directory)
        }

        func save(_ lines: [LyricLine], for track: Track, savedAt: Date, exactLookupFailed: Bool?) throws {
            let entry = LyricsCache.Entry(lines: lines, linesSavedAt: savedAt, exactLookupFailed: exactLookupFailed)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: directory.appending(path: "\(track.id).json"))
        }
    }

    private func track(seconds: Int = 200) -> Track {
        Track(
            id: "track\(UUID().uuidString.filter(\.isLetter))",
            name: "Song",
            durationMs: seconds * 1000,
            artists: [Artist(name: "Artist")],
            album: Album(name: "Album", images: [])
        )
    }

    private func record(duration: Double?, plain: String? = "hello") -> LRCLIBRecord {
        LRCLIBRecord(
            trackName: "Song",
            artistName: "Artist",
            albumName: "Album",
            duration: duration,
            instrumental: false,
            plainLyrics: plain,
            syncedLyrics: nil
        )
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @Test func searchFailureKeepsExactUnsyncedOnlyForUncancelledFreshLoad() {
        #expect(LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: false,
            isCancelled: false,
            error: LyricsError.server(503)
        ))
        #expect(LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: false,
            isCancelled: false,
            error: URLError(.timedOut)
        ))
        // URLError(.cancelled) must not save unchecked plain lyrics even if Task.isCancelled is false.
        #expect(!LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: false,
            isCancelled: false,
            error: URLError(.cancelled)
        ))
        #expect(!LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: false,
            isCancelled: false,
            error: CancellationError()
        ))
        #expect(!LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: false,
            isCancelled: true,
            error: LyricsError.server(503)
        ))
        // Refreshing saved lyrics must throw on search failure so their refresh date isn't reset.
        #expect(!LyricsService.shouldReturnExactUnsyncedOnSearchFailure(
            refreshing: true,
            isCancelled: false,
            error: LyricsError.server(503)
        ))
    }

    @Test func cancelledExactLookupDoesNotFallThroughToSearch() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.stub.stub("GET", Harness.get, .failure(.cancelled))
        harness.stub.stub("GET", Harness.search, json: "[]")

        await #expect {
            try await harness.service.lyrics(for: track())
        } throws: { error in
            (error as? URLError)?.code == .cancelled
        }
        #expect(harness.stub.requests("GET", Harness.search).isEmpty)
    }

    @Test func cancelledSearchDoesNotSaveExactPlainLyrics() async {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        harness.stub.stub("GET", Harness.get, json: json([
            "trackName": "Song",
            "artistName": "Artist",
            "albumName": "Album",
            "duration": 200,
            "instrumental": false,
            "plainLyrics": "hello"
        ]))
        harness.stub.stub("GET", Harness.search, .failure(.cancelled))

        await #expect {
            try await harness.service.lyrics(for: song)
        } throws: { error in
            (error as? URLError)?.code == .cancelled
        }
        #expect(await harness.store.savedLines(for: song.id) == nil)
    }

    @Test func failedSearchDuringRefreshPreservesSavedPlainRefreshDate() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        let savedAt = Date(timeIntervalSinceNow: -10 * 24 * 60 * 60)
        try harness.save(LRCParser.plainLines("saved plain"), for: song, savedAt: savedAt, exactLookupFailed: false)
        harness.stub.stub("GET", Harness.get, json: json([
            "trackName": "Song",
            "artistName": "Artist",
            "albumName": "Album",
            "duration": 200,
            "instrumental": false,
            "plainLyrics": "exact plain"
        ]))
        harness.stub.stub("GET", Harness.search, .init(status: 503))

        let lines = try await harness.service.lyrics(for: song)
        #expect(lines.map(\.text) == ["saved plain"])
        let kept = try #require(await LyricsCache(directory: harness.directory).savedLines(for: song.id))
        let keptDate = try #require(kept.savedAt)
        #expect(abs(keptDate.timeIntervalSince(savedAt)) < 0.001)
    }

    @Test func failedSearchDuringRefreshDoesNotPromoteUncertainSyncedLyrics() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        let savedAt = Date(timeIntervalSinceNow: -10 * 24 * 60 * 60)
        let synced = LRCParser.parse("[00:10.00]Saved synced")
        try harness.save(synced, for: song, savedAt: savedAt, exactLookupFailed: true)
        harness.stub.stub("GET", Harness.get, json: json([
            "trackName": "Song",
            "artistName": "Artist",
            "albumName": "Album",
            "duration": 200,
            "instrumental": false,
            "plainLyrics": "exact plain"
        ]))
        harness.stub.stub("GET", Harness.search, .init(status: 503))

        let lines = try await harness.service.lyrics(for: song)
        #expect(lines == synced)
        let kept = try #require(await LyricsCache(directory: harness.directory).savedLines(for: song.id))
        let keptDate = try #require(kept.savedAt)
        #expect(abs(keptDate.timeIntervalSince(savedAt)) < 0.001)
        #expect(kept.exactLookupFailed == true)
    }

    @Test func searchDurationRequiresAValue() async {
        #expect(!LyricsService.matchesDuration(record(duration: nil), targetSeconds: 1))
        #expect(!LyricsService.matchesDuration(record(duration: nil), targetSeconds: 200))
        #expect(LyricsService.matchesDuration(record(duration: 203), targetSeconds: 200))
        #expect(!LyricsService.matchesDuration(record(duration: 204), targetSeconds: 200))

        let harness = Harness()
        defer { harness.cleanUp() }
        harness.stub.stub("GET", Harness.get, .init(status: 404))
        let missingDuration = json([
            "trackName": "Song",
            "artistName": "Artist",
            "albumName": "Album",
            "instrumental": false,
            "plainLyrics": "wrong durationless match"
        ])
        harness.stub.stub("GET", Harness.search, json: "[\(missingDuration)]")
        await #expect {
            try await harness.service.lyrics(for: track(seconds: 2))
        } throws: { error in
            if case LyricsError.notFound = error { true } else { false }
        }
    }

    /// Search's guess was all there was. The exact lookup now answers, though search is down.
    @Test func aRefreshTakesTheExactLyricsOverAnEarlierGuess() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        try harness.save(LRCParser.plainLines("guess"), for: song, savedAt: Date().addingTimeInterval(-10 * 24 * 60 * 60), exactLookupFailed: true)
        harness.stub.stub("GET", Harness.get, json: json(["trackName": "Song", "artistName": "Artist", "duration": 200, "plainLyrics": "exact"]))
        harness.stub.stub("GET", Harness.search, .init(status: 503))

        #expect(try await harness.service.lyrics(for: song).map(\.text) == ["exact"])
        let saved = await harness.store.savedLines(for: song.id)
        #expect(saved?.lines.map(\.text) == ["exact"])
        #expect(saved?.exactLookupFailed == false)
    }

    /// The exact lookup is down, so all there is to go on is search, which has another record.
    @Test(arguments: [true, false])
    func anExactMatchIsOnlyReplacedBySyncedLyricsWhileTheExactLookupIsDown(isSynced: Bool) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        try harness.save(LRCParser.plainLines("exact"), for: song, savedAt: Date().addingTimeInterval(-10 * 24 * 60 * 60), exactLookupFailed: false)
        harness.stub.stub("GET", Harness.get, .init(status: 503))
        var found: [String: Any] = ["trackName": "Song", "artistName": "Artist", "duration": 200]
        if isSynced { found["syncedLyrics"] = "[00:10.00]synced" } else { found["instrumental"] = true }
        harness.stub.stub("GET", Harness.search, json: "[\(json(found))]")

        #expect(try await harness.service.lyrics(for: song).map(\.text) == [isSynced ? "synced" : "exact"])
        let saved = await harness.store.savedLines(for: song.id)
        #expect(saved?.lines.map(\.text) == [isSynced ? "synced" : "exact"])
        #expect(saved?.exactLookupFailed == isSynced)
    }

    /// Only search answered the first time, with an instrumental mark. Now the exact lookup has words.
    @Test func wordsReplaceAnInstrumentalGuessWhileSearchIsDown() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let song = track()
        try harness.save([.instrumental], for: song, savedAt: Date().addingTimeInterval(-10 * 24 * 60 * 60), exactLookupFailed: false)
        harness.stub.stub("GET", Harness.get, json: json(["trackName": "Song", "artistName": "Artist", "duration": 200, "plainLyrics": "words"]))
        harness.stub.stub("GET", Harness.search, .init(status: 503))

        #expect(try await harness.service.lyrics(for: song).map(\.text) == ["words"])
        #expect(await harness.store.savedLines(for: song.id)?.lines.map(\.text) == ["words"])
    }

    @Test func syncedLyricsWithOnlyMusicNotesGiveWayToThePlainOnes() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        harness.stub.stub("GET", Harness.get, json: json([
            "trackName": "Song", "artistName": "Artist", "duration": 200,
            "syncedLyrics": "[00:01.00]♪\n[01:00.00]♪", "plainLyrics": "words"
        ]))
        harness.stub.stub("GET", Harness.search, json: "[]")

        #expect(try await harness.service.lyrics(for: track()).map(\.text) == ["words"])
    }

    @Test(arguments: ["-9223372036854775808", "9223372036854775807", "-9000000000000", "99999999999999999999999"])
    func anImpossibleOffsetIsIgnored(_ offset: String) {
        let lines = LRCParser.parse("[offset:\(offset)]\n[00:10.00]one\n[00:20.00]two")
        #expect(lines.map(\.text) == ["one", "two"])
        #expect(lines.map(\.time) == [10, 20])
    }

    @Test func netEaseRepeatedLinesUseTheFirstExactReadingBeforeFallbacks() {
        let source: [NetEaseLyricsService.RomanizedLine] = [
            .init(key: "音乐", romanized: "yin yue"),
            .init(key: "a", romanized: "a"),
            .init(key: "音乐a", romanized: "first"),
            .init(key: "音乐a", romanized: "second"),
            .init(key: "", romanized: "noise")
        ]
        let lines = LRCParser.plainLines("音樂， A\n音乐a\n…\n音樂， A\n未知\n未知")
        #expect(NetEaseLyricsService.romanizations(for: lines, using: source) == [
            0: "first", 1: "first", 3: "first"
        ])
        #expect(NetEaseLyricsService.romanizations(for: lines, using: []).isEmpty)
    }

    @Test func netEaseRepeatedFallbacksKeepSongOrderAndLineIDs() {
        let source: [NetEaseLyricsService.RomanizedLine] = [
            .init(key: "你好世界", romanized: "ni hao shi jie"),
            .init(key: "好", romanized: "first"),
            .init(key: "世", romanized: "pair"),
            .init(key: "好", romanized: "second"),
            .init(key: "世", romanized: "pair")
        ]
        let lines = LRCParser.plainLines("好世\n世界\n好世\n世界")
        #expect(NetEaseLyricsService.romanizations(for: lines, using: source) == [
            0: "first pair", 1: "shi jie", 2: "first pair", 3: "shi jie"
        ])
    }

    @Test func netEaseMatchingIgnoresEmptyKeys() {
        let lines = [
            NetEaseLyricsService.RomanizedLine(key: "", romanized: "noise"),
            NetEaseLyricsService.RomanizedLine(key: "ab", romanized: "a b"),
            NetEaseLyricsService.RomanizedLine(key: "c", romanized: "c")
        ]
        #expect(NetEaseLyricsService.romanize(key: "abc", using: lines) == "a b c")

        let interrupted = [
            NetEaseLyricsService.RomanizedLine(key: "ab", romanized: "a b"),
            NetEaseLyricsService.RomanizedLine(key: "", romanized: "noise"),
            NetEaseLyricsService.RomanizedLine(key: "c", romanized: "c")
        ]
        #expect(NetEaseLyricsService.romanize(key: "abc", using: interrupted) == nil)
    }

    @Test func netEaseSubstringMatchingSlicesMatchedRange() {
        let lines = [
            NetEaseLyricsService.RomanizedLine(key: "你好世界", romanized: "ni hao shi jie")
        ]
        #expect(NetEaseLyricsService.romanize(key: "好世", using: lines) == "hao shi")

        let decomposed = [
            NetEaseLyricsService.RomanizedLine(key: "a\u{00E9}b", romanized: "one two three")
        ]
        #expect(NetEaseLyricsService.romanize(key: "e\u{0301}", using: decomposed) == "two")
    }

    @Test func aLengthNoSongHasIsNoMatch() {
        let track = Track(id: "a", name: "A", durationMs: 200_000, artists: [Artist(name: "B")], album: Album(name: "C", images: []))
        #expect(NetEaseLyricsService.matchesDuration(202_000, of: track))
        for ms in [Int.min, -1, 0, 204_000, .max] { #expect(!NetEaseLyricsService.matchesDuration(ms, of: track)) }
    }
}
