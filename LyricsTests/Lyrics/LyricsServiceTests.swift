import Foundation
import Testing
@testable import Lyrics

/// LRCLIB as the tests stub it. The lyrics are made up.
private struct LRCLIB {
    static let get = "/api/get"
    static let search = "/api/search"

    let stub = StubSpotify()
    let store: LyricsCache
    let service: LyricsService
    /// Where `store` keeps its songs.
    let directory: URL

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        directory = FileManager.default.temporaryDirectory.appending(path: "LyricsServiceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = LyricsCache(directory: directory)
        service = LyricsService(session: stub.session, store: store, now: now)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The titles searched for, in order.
    var searches: [String?] {
        stub.requests("GET", Self.search).map { $0.query["track_name"] }
    }

    /// Saves `lines` as an earlier version of the app did, `days` ago.
    func save(_ lines: [LyricLine], for track: Track, daysAgo days: Double, exactLookupFailed: Bool? = nil) throws {
        let entry = LyricsCache.Entry(lines: lines, linesSavedAt: Date(timeIntervalSinceNow: -days * 24 * 60 * 60), exactLookupFailed: exactLookupFailed)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: directory.appending(path: "\(track.id).json"))
    }
}

/// The time, moved on by hand.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0

    var now: Date { lock.withLock { Date(timeIntervalSinceNow: offset) } }

    func advance(days: Double) {
        lock.withLock { offset += days * 24 * 60 * 60 }
    }
}

private func track(_ title: String = "Porch Light", artist: String = "The Made Ups", seconds: Int = 200) -> Track {
    Track(id: "track\(UUID().uuidString.filter(\.isLetter))", name: title, durationMs: seconds * 1000, artists: [Artist(name: artist)], album: Album(name: "Album", images: []))
}

private func record(
    _ title: String = "Porch Light",
    artist: String = "The Made Ups",
    seconds: Double = 200,
    instrumental: Bool = false,
    plain: String? = nil,
    synced: String? = nil
) -> LRCLIBRecord {
    LRCLIBRecord(trackName: title, artistName: artist, albumName: "Album", duration: seconds, instrumental: instrumental, plainLyrics: plain, syncedLyrics: synced)
}

private func json(_ record: LRCLIBRecord) -> String {
    var object: [String: Any] = [:]
    object["trackName"] = record.trackName
    object["artistName"] = record.artistName
    object["albumName"] = record.albumName
    object["duration"] = record.duration
    object["instrumental"] = record.instrumental
    object["plainLyrics"] = record.plainLyrics
    object["syncedLyrics"] = record.syncedLyrics
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func json(_ records: [LRCLIBRecord]) -> String {
    "[\(records.map { json($0) }.joined(separator: ","))]"
}

private let plain = [LyricLine(id: 0, time: 0, text: "I left the porch light burning", isSynced: false)]
private let english = "[00:10.00]I left the porch light burning\n[00:14.00]Tell me when the summer ends"
private let hangul = "[00:10.00]비가 내리는 밤\n[00:14.00]너를 기다려"
private let romanized = "[00:10.00]Biga naerineun bam\n[00:14.00]Neoreul gidaryeo"
/// An English song with each line's Korean translation under it.
private let bilingual = "[00:10.00]I left the porch light burning\n[00:10.00]불을 켜 두었어\n[00:14.00]Tell me when the summer ends\n[00:14.00]여름이 끝나면 말해 줘"

@Suite("LRCLIB lookups")
struct LyricsServiceTests {
    // MARK: Instrumental marks

    @Test func anInstrumentalMarkGivesWayToASyncedCopy() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(instrumental: true)))
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record(instrumental: true), record(synced: english)]))
        let lines = try await lrclib.service.lyrics(for: track())
        #expect(lines.map(\.text) == ["I left the porch light burning", "Tell me when the summer ends"])
    }

    @Test func anInstrumentalStaysOneWithoutASyncedCopy() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(instrumental: true)))
        // Plain words, or synced ones of another length, aren't enough to doubt it.
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record(plain: "Words"), record(seconds: 260, synced: english)]))
        #expect(try await lrclib.service.lyrics(for: track()) == [.instrumental])
    }

    @Test func anInstrumentalStaysOneWhenSearchFails() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(instrumental: true)))
        lrclib.stub.stub("GET", LRCLIB.search, .init(status: 503))
        #expect(try await lrclib.service.lyrics(for: track()) == [.instrumental])
    }

    @Test func syncedExactLyricsNeedNoSearch() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(synced: english)))
        let lines = try await lrclib.service.lyrics(for: track())
        #expect(lines.count == 2)
        #expect(lrclib.searches.isEmpty)
    }

    // MARK: Romanized copies

    @Test func aRomanizedCopyListedFirstIsNotPicked() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 503))
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record(synced: romanized), record(synced: hangul), record(synced: hangul)]))
        let song = track()
        #expect(try await lrclib.service.lyrics(for: song).first?.text == "비가 내리는 밤")
        // Search's pick, as the exact lookup failed, so it's checked again within a week.
        #expect(await lrclib.store.savedLines(for: song.id)?.exactLookupFailed == true)
    }

    @Test func theScriptMostCopiesUseWins() {
        func pick(_ synced: [String]) -> String? {
            LyricsService.bestLines(in: synced.map { record(synced: $0) })?.map(\.text).joined(separator: "/")
        }
        let words = LRCParser.parse(english).map(\.text).joined(separator: "/")
        let korean = LRCParser.parse(hangul).map(\.text).joined(separator: "/")
        #expect(pick([romanized, hangul, hangul]) == korean)
        // One copy of an English song with a translation doesn't win, first or not.
        #expect(pick([english, bilingual, english]) == words)
        #expect(pick([bilingual, english, english]) == words)
        // Without a majority, and among copies in the same script, the first one does.
        #expect(pick([hangul, romanized]) == korean)
        #expect(pick([english, bilingual]) == words)
        #expect(pick([]) == nil)
    }

    /// "Instrumental" is the app's own word, which says nothing about the song's script.
    @Test func instrumentalMarksDontOutvoteTheWords() {
        let words = record(plain: "비가 내리는 밤")
        let mark = record(instrumental: true)
        #expect(LyricsService.bestLines(in: [words, mark, mark])?.first?.text == "비가 내리는 밤")
        #expect(LyricsService.bestLines(in: [mark, words]) == [.instrumental])
        #expect(LyricsService.bestLines(in: [mark]) == [.instrumental])
    }

    /// LRCLIB's exact match for the song is only plain, but it does show the song's script.
    @Test func anExactPlainMatchSaysWhichScriptTheSongIsIn() async throws {
        let copies = [record(synced: romanized), record(synced: romanized), record(synced: hangul)]
        for (exact, found) in [
            ("비가 내리는 밤", Array(copies.dropFirst())),
            ("비가 내리는 밤", copies),
            // Romanized itself, so what most copies use decides.
            ("biga naerineun bam", [record(synced: hangul), record(synced: hangul), record(synced: romanized)]),
        ] {
            let lrclib = LRCLIB()
            defer { lrclib.cleanUp() }
            lrclib.stub.stub("GET", LRCLIB.get, json: json(record(plain: exact)))
            lrclib.stub.stub("GET", LRCLIB.search, json: json(found))
            #expect(try await lrclib.service.lyrics(for: track()).first?.text == "비가 내리는 밤")
        }
    }

    @Test func syncedCopiesComeBeforePlainOnes() {
        let records = [record(plain: "First\nSecond"), record(instrumental: true), record(synced: english)]
        #expect(LyricsService.bestLines(in: records)?.first?.isSynced == true)
        #expect(LyricsService.bestLines(in: Array(records.prefix(2)))?.map(\.text) == ["First", "Second"])
    }

    @Test func bestLinesMatchesEagerSelectionAcrossEdgeCases() {
        func referenceBestLines(in records: [LRCLIBRecord], isNonLatin: Bool) -> [LyricLine]? {
            let usable: [[LyricLine]] = records.compactMap { record in
                if record.instrumental == true { return [.instrumental] }
                if let synced = record.syncedLyrics, !synced.isEmpty {
                    let parsed = LRCParser.parse(synced)
                    if !LRCParser.markingNoteBreaks(parsed).isEmpty { return parsed }
                }
                if let plain = record.plainLyrics {
                    let plainLines = LRCParser.plainLines(plain)
                    if !plainLines.isEmpty { return plainLines }
                }
                return nil
            }
            func firstInUsualScript(_ copies: [[LyricLine]]) -> [LyricLine]? {
                let flags = copies.map(Romanizer.isInNonLatinScript)
                let nonLatinCount = flags.filter { $0 }.count
                guard nonLatinCount * 2 != copies.count else { return copies.first }
                return flags.firstIndex(of: nonLatinCount * 2 > copies.count).map { copies[$0] }
            }
            let synced = usable.filter { $0.first?.isSynced == true }
            if isNonLatin, let copy = synced.first(where: Romanizer.isInNonLatinScript) { return copy }
            if !synced.isEmpty { return firstInUsualScript(synced) }
            if usable.first == [.instrumental] { return usable.first }
            return firstInUsualScript(usable.filter { $0 != [.instrumental] })
        }

        let noteOnly = "[00:05.00]♪\n[00:10.00]♫ ♬"
        let mixedNote = "[00:05.00]♪\n[00:10.00]First sung line"
        let malformed = "[ar:Artist]\nnot a lyric\n[00:10.00]   "
        let altEnglish = "[00:10.00]Second English copy"
        let altHangul = "[00:10.00]두 번째 한국어"
        let pool: [LRCLIBRecord] = [
            record(instrumental: true, plain: "Ignored plain", synced: hangul),
            record(plain: "Instrumental"),
            record(plain: "   \n\t  "),
            record(plain: "First\nSecond"),
            record(plain: "비가 내리는 밤"),
            record(plain: "  Instrumental  ", synced: malformed),
            record(plain: "Fallback words", synced: noteOnly),
            record(plain: "Fallback Korean", synced: malformed),
            record(synced: ""),
            record(synced: noteOnly),
            record(synced: malformed),
            record(synced: mixedNote),
            record(synced: english),
            record(synced: altEnglish),
            record(synced: hangul),
            record(synced: altHangul),
            record(synced: romanized),
            record(synced: bilingual),
        ]

        // Deterministic PRNG (xorshift64) so failures are reproducible.
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        func nextInt(_ upperBound: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(upperBound))
        }

        for count in [0, 1, 2, 3, 4, 5, 10, 12] {
            let trials = count <= 1 ? pool.count : 80
            for trial in 0..<trials {
                let sample: [LRCLIBRecord] = if count == 0 {
                    []
                } else if count == 1 {
                    [pool[trial]]
                } else {
                    (0..<count).map { _ in pool[nextInt(pool.count)] }
                }
                for isNonLatin in [false, true] {
                    #expect(
                        LyricsService.bestLines(in: sample, isNonLatin: isNonLatin)
                            == referenceBestLines(in: sample, isNonLatin: isNonLatin)
                    )
                }
            }
        }
    }

    @Test func bestLinesPreservesTieOrderDuplicatesAndFallbackRules() {
        let noteOnly = "[00:05.00]♪"
        let mixedNote = "[00:05.00]♪\n[00:10.00]Keep note line"
        let malformed = "no timestamps here"
        let english2 = "[00:10.00]Another English line"
        let hangul2 = "[00:10.00]또 다른 한국어"

        // Known non-Latin song picks the first non-Latin synced copy even when Latin leads in count.
        let nonLatinRecords = [
            record(synced: malformed),
            record(synced: noteOnly),
            record(instrumental: true, synced: hangul2),
            record(synced: english),
            record(synced: english2),
            record(synced: hangul),
            record(synced: hangul2),
        ]
        #expect(LyricsService.bestLines(in: nonLatinRecords, isNonLatin: true)?.first?.text == "비가 내리는 밤")

        // When no non-Latin synced copy exists, a known non-Latin song still falls back to the first synced copy.
        #expect(
            LyricsService.bestLines(in: [record(synced: english), record(synced: english2)], isNonLatin: true)?.first?.text
                == "I left the porch light burning"
        )

        // Duplicate copies count toward majority and preserve the first copy on ties or wins.
        #expect(
            LyricsService.bestLines(in: [record(synced: english), record(synced: hangul), record(synced: hangul)])?.first?.text
                == "비가 내리는 밤"
        )
        #expect(
            LyricsService.bestLines(in: [record(synced: english), record(synced: hangul), record(synced: english2), record(synced: hangul2)])?.first?.text
                == "I left the porch light burning"
        )

        // Note-only synced falls through to plain when no other synced exists, while mixed note lines stay raw.
        #expect(
            LyricsService.bestLines(in: [record(plain: "Plain fallback", synced: noteOnly)])?.map(\.text)
                == ["Plain fallback"]
        )
        #expect(
            LyricsService.bestLines(in: [record(synced: mixedNote)])?.map(\.text)
                == ["♪", "Keep note line"]
        )

        // Plain "Instrumental" behaves like an instrumental mark when first, and is skipped after words.
        #expect(LyricsService.bestLines(in: [record(plain: "   "), record(plain: "  Instrumental  "), record(plain: "Words")]) == [.instrumental])
        #expect(LyricsService.bestLines(in: [record(plain: "Words"), record(plain: "Instrumental"), record(plain: "비가")])?.map(\.text) == ["Words"])
    }

    // MARK: How long lyrics are kept

    @Test func lyricsFoundWhileTheExactLookupFailedAreCheckedSooner() {
        let words = LRCParser.parse(english)
        let tenDaysAgo = Date(timeIntervalSinceNow: -10 * 24 * 60 * 60)
        let yesterday = Date(timeIntervalSinceNow: -24 * 60 * 60)
        #expect(LyricsService.isFresh(words, savedAt: tenDaysAgo, exactLookupFailed: false))
        #expect(!LyricsService.isFresh(words, savedAt: tenDaysAgo, exactLookupFailed: true))
        #expect(LyricsService.isFresh(words, savedAt: yesterday, exactLookupFailed: true))
        #expect(!LyricsService.isFresh([.instrumental], savedAt: tenDaysAgo, exactLookupFailed: false))
        #expect(!LyricsService.isFresh(words, savedAt: nil, exactLookupFailed: false))
    }

    /// A song saved before the app kept how its lyrics were found may be a romanized copy, unless
    /// it isn't in Latin script.
    @Test func olderSavedSongsInLatinScriptAreCheckedOnce() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let song = track()
        try lrclib.save(LRCParser.parse(romanized), for: song, daysAgo: 10)
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(synced: hangul)))
        #expect(try await lrclib.service.lyrics(for: song).first?.text == "비가 내리는 밤")
        #expect(await lrclib.store.savedLines(for: song.id)?.exactLookupFailed == false)

        let korean = track()
        try lrclib.save(LRCParser.parse(hangul), for: korean, daysAgo: 10)
        #expect(try await lrclib.service.lyrics(for: korean).count == 2)
        #expect(lrclib.stub.requests("GET", LRCLIB.get).count == 1)
    }

    @Test func savedLyricsStayWhenCheckingThemFails() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let song = track()
        try lrclib.save(LRCParser.parse(english), for: song, daysAgo: 10, exactLookupFailed: true)
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 503))
        lrclib.stub.stub("GET", LRCLIB.search, .init(status: 503))
        #expect(try await lrclib.service.lyrics(for: song).count == 2)
    }

    /// Search's copy may be timed for another version. Checked twice, as the first check mustn't
    /// make the saved copy look like one of search's.
    @Test(arguments: [nil, false]) func savedLyricsAreKeptOverSearchsWhileTheExactLookupIsDown(flag: Bool?) async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let song = track()
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 503))
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record(synced: "[00:07.50]I left the porch light burning")]))
        var saved = LRCParser.parse(english)
        for _ in 0..<2 {
            try lrclib.save(saved, for: song, daysAgo: 100, exactLookupFailed: flag)
            let service = LyricsService(session: lrclib.stub.session, store: LyricsCache(directory: lrclib.directory))
            #expect(try await service.lyrics(for: song).first?.time == 10)
            let kept = try #require(await LyricsCache(directory: lrclib.directory).savedLines(for: song.id))
            #expect(kept.exactLookupFailed == flag)
            saved = kept.lines
        }
        #expect(lrclib.searches.count == 2)
    }

    /// A romanized copy saved before the app kept how it was found is what that check is for.
    @Test func aSavedRomanizedCopyGivesWayToSearchsInTheSongsScript() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let song = track()
        try lrclib.save(LRCParser.parse(romanized), for: song, daysAgo: 10)
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 503))
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record(synced: hangul)]))
        #expect(try await lrclib.service.lyrics(for: song).first?.text == "비가 내리는 밤")
    }

    /// The Mac app can stay open for weeks, so lyrics it already looked up get old too.
    @Test func lyricsAreCheckedAgainInAnAppLeftOpen() async throws {
        let clock = TestClock()
        let lrclib = LRCLIB(now: { clock.now })
        defer { lrclib.cleanUp() }
        let song = track()
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(plain: "I left the porch light burning")))
        lrclib.stub.stub("GET", LRCLIB.search, json: "[]")
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == false)
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == false)
        #expect(lrclib.stub.requests("GET", LRCLIB.get).count == 1)

        // Eight days on, someone has synced them.
        clock.advance(days: 8)
        try lrclib.save(plain, for: song, daysAgo: 8)
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(synced: english)))
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == true)
    }

    @Test func aFailedCheckOfSavedLyricsIsTriedAgainLater() async throws {
        let clock = TestClock()
        let lrclib = LRCLIB(now: { clock.now })
        defer { lrclib.cleanUp() }
        let song = track()
        try lrclib.save(plain, for: song, daysAgo: 10)
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 503))
        lrclib.stub.stub("GET", LRCLIB.search, .init(status: 503))
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == false)
        let requests = lrclib.stub.requests("GET", LRCLIB.get).count
        // Not right away.
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == false)
        #expect(lrclib.stub.requests("GET", LRCLIB.get).count == requests)

        clock.advance(days: 0.1)
        lrclib.stub.stub("GET", LRCLIB.get, json: json(record(synced: english)))
        #expect(try await lrclib.service.lyrics(for: song).first?.isSynced == true)
    }

    /// Songs from the user's own files go by an address, which can be longer than a file name
    /// may be and has characters one can't.
    @Test func songsFromFilesAreSavedToo() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let long = String(repeating: "%E6%AD%8C", count: 60)
        let first = "spotify:local:The+Made+Ups:Album:\(long):200"
        let second = "spotify:local:The+Made+Ups:Album:\(long):201"
        await lrclib.store.setLines(LRCParser.parse(english), for: first)
        await lrclib.store.setLines([.instrumental], for: second)

        let reopened = LyricsCache(directory: lrclib.directory)
        #expect(await reopened.savedLines(for: first)?.lines.count == 2)
        #expect(await reopened.savedLines(for: second)?.lines == [.instrumental])
        #expect(await reopened.savedLines(for: "") == nil)
    }

    /// Entries from before `exactLookupFailed` still decode, translations and all.
    @Test func olderSavedSongsStillDecode() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        let old = #"{"lines":[{"id":0,"time":0,"text":"Instrumental","isSynced":false}],"linesSavedAt":700000000,"translations":{"es>en|fast":{"Hola":"Hello"}}}"#
        try FileManager.default.createDirectory(at: lrclib.directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: lrclib.directory.appending(path: "oldsong.json"))
        let saved = try #require(await lrclib.store.savedLines(for: "oldsong"))
        #expect(saved.lines == [.instrumental])
        #expect(saved.savedAt != nil)
        #expect(saved.exactLookupFailed == nil)
        #expect(await lrclib.store.translations(for: "oldsong", key: "es>en|fast") == ["Hola": "Hello"])
        // The label saved by earlier versions is known for what it is.
        #expect(Romanizer.lineLanguages(of: saved.lines).isEmpty)
    }

    // MARK: Files without an artist

    @Test func aFileWithoutAnArtistDoesNotGetAnotherSongsLyrics() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.search, json: json([record("Home", artist: "One Band", synced: english), record("Home", artist: "Another Band", synced: hangul)]))
        await #expect {
            try await lrclib.service.lyrics(for: track("Home", artist: ""))
        } throws: { error in
            if case LyricsError.notFound = error { true } else { false }
        }
        // LRCLIB answers an exact lookup without an artist with an error, so it isn't asked.
        #expect(lrclib.stub.requests("GET", LRCLIB.get).isEmpty)
        let search = try #require(lrclib.stub.requests("GET", LRCLIB.search).first)
        #expect(search.query["artist_name"] == nil)
    }

    @Test func aFileWithoutAnArtistGetsTheOnlySongWithItsTitle() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.search, json: json([
            // Another title, and another length.
            record("Home Again", artist: "Another Band", synced: hangul),
            record("Home", artist: "Another Band", seconds: 150, synced: hangul),
            record("home", artist: "One Band", synced: english),
            record("Home", artist: "One band", synced: english),
        ]))
        let file = track("Home", artist: " ")
        let lines = try await lrclib.service.lyrics(for: file)
        #expect(lines.first?.text == "I left the porch light burning")
        // It's a guess, so it's checked again as soon as other uncertain lyrics.
        #expect(await lrclib.store.savedLines(for: file.id)?.exactLookupFailed == true)
    }

    // MARK: Titles with a version

    @Test(arguments: [
        ("ALONE - 2012 Remaster", "ALONE"),
        ("The Sound Of The Crowd - 12'' Version / 2012 Remaster", "The Sound Of The Crowd"),
        ("Easterly - 2009 Remaster", "Easterly"),
        ("Porch Light - Remastered", "Porch Light"),
        ("Porch Light - Radio Edit", "Porch Light"),
        ("Porch Light - Mono", "Porch Light"),
        ("Porch Light - From \"The Long Road\"", "Porch Light"),
        ("Porch Light (feat. Somebody)", "Porch Light"),
        ("Porch Light [Ft. Somebody & Friends]", "Porch Light"),
        ("Porch Light (feat. Somebody) - Radio Edit", "Porch Light"),
        ("Porch Light - Album Version (Explicit)", "Porch Light"),
        ("Porch Light - 40th Anniversary Version", "Porch Light"),
        ("Porch Light - From \"The French Road Live\"", "Porch Light"),
        ("Porch Light - From “The Karaoke Night”", "Porch Light"),
        // Only the last part is about the version.
        ("Porch - Light - 2009 Remaster", "Porch - Light"),
    ])
    func versionNotesAreCutFromTitles(title: String, expected: String) {
        #expect(LyricsService.baseTitle(of: title) == expected)
    }

    @Test(arguments: [
        "Porch Light",
        "Porch - Light",
        "Porch Light - Part II",
        // Sung differently, or not at all.
        "Porch Light - Live",
        "Porch Light - Live / 2009 Remaster",
        "Porch Light - Demo Version",
        "Porch Light - Instrumental Version",
        "Porch Light - Japanese Version",
        "Porch Light - Somebody Remix",
        "Porch Light - Swedish Version",
        "Porch Light - Version Française",
        "Porch Light - Eng. Version",
        "Porch Light - Inst. Version",
        "Porch Light - Swedish Version / 2010 Remaster",
        "Porch Light - Dub Mix",
        "Porch Light - From \"The Long Road\" / Instrumental",
        "Porch Light - From Live at the Hall",
        // Not a note, though it has a word of one in it.
        "Porch Light - Mixtape",
        "Version (Of Me)",
        "Featherweight (Feather)",
    ])
    func otherTitlesAreLeftAlone(title: String) {
        #expect(LyricsService.baseTitle(of: title) == nil)
    }

    @Test func theBaseTitleIsSearchedWhenTheFullOneFindsNothing() async throws {
        let lrclib = LRCLIB()
        defer { lrclib.cleanUp() }
        lrclib.stub.stub("GET", LRCLIB.get, .init(status: 404))
        lrclib.stub.stub("GET", LRCLIB.search) { request in
            request.query["track_name"] == "Porch Light"
                // The one of another length is another version.
                ? .json(json([record(seconds: 240, synced: hangul), record(synced: english)]))
                : .json("[]")
        }
        let song = track("Porch Light - 2009 Remaster")
        #expect(try await lrclib.service.lyrics(for: song).first?.text == "I left the porch light burning")
        #expect(lrclib.searches == ["Porch Light - 2009 Remaster", "Porch Light"])
        // LRCLIB answered that it doesn't have this version, so there's nothing to check sooner.
        #expect(await lrclib.store.savedLines(for: song.id)?.exactLookupFailed == false)
    }

    @Test func theBaseTitleIsNotSearchedOtherwise() async throws {
        // The first search found it.
        let found = LRCLIB()
        defer { found.cleanUp() }
        found.stub.stub("GET", LRCLIB.get, .init(status: 404))
        found.stub.stub("GET", LRCLIB.search, json: json([record(synced: english)]))
        _ = try await found.service.lyrics(for: track("Porch Light - 2009 Remaster"))
        #expect(found.searches.count == 1)

        // The first search failed, so what LRCLIB has isn't known yet.
        let failed = LRCLIB()
        defer { failed.cleanUp() }
        failed.stub.stub("GET", LRCLIB.get, .init(status: 404))
        failed.stub.stub("GET", LRCLIB.search, .init(status: 503))
        await #expect(throws: LyricsError.self) {
            try await failed.service.lyrics(for: track("Porch Light - 2009 Remaster"))
        }
        #expect(failed.searches.count == 1)

        // A plain title has nothing to cut.
        let plain = LRCLIB()
        defer { plain.cleanUp() }
        plain.stub.stub("GET", LRCLIB.get, .init(status: 404))
        plain.stub.stub("GET", LRCLIB.search, json: "[]")
        await #expect(throws: LyricsError.self) { try await plain.service.lyrics(for: track()) }
        #expect(plain.searches.count == 1)
    }
}
