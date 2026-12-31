import CoreGraphics
import Foundation
import Testing
@testable import Lyrics

private func track(_ id: String = "tr1") -> Track {
    Track(id: id, name: "Porch Light", durationMs: 1000, artists: [Artist(name: "The Made Ups")], album: Album(name: "Album", images: []))
}

private func kept(_ texts: String..., of id: String = "tr1", at time: TimeInterval = 12) -> KeptLine {
    KeptLine(texts.enumerated().map { LyricLine(id: $0.offset, time: time, text: $0.element) }, of: track(id), ink: nil)
}

@MainActor
@Suite("Kept lines")
struct KeptLinesTests {
    private let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/Kept Lines.json")

    // MARK: Saved lines

    @Test func linesAreThereAgainNextTime() throws {
        let line = kept("Leave the light on", "I'll be home")
        try KeptLines(file: file).keep(line)
        #expect(KeptLines(file: file).lines == [line])
    }

    /// From before lines had all of the cover's colors.
    @Test func linesSavedByAnOlderVersionStillOpen() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        [{"text": "Leave the light on", "time": 12.5, "trackURI": "spotify:track:tr1", "title": "Porch Light",
          "artist": "The Made Ups", "ink": {"red": 0.9, "green": 0.8, "blue": 0.7}, "keptAt": 780000000}]
        """.utf8).write(to: file)
        let line = try #require(KeptLines(file: file).lines.first)
        #expect(line.text == "Leave the light on")
        #expect(line.time == 12.5)
        #expect(line.wash == nil)
        // It's written on its own color then.
        #expect(line.ground == CoverWash(CoverInk(red: 0.9, green: 0.8, blue: 0.7).card))
    }

    /// The next line kept would replace them.
    @Test func aFileThatCantBeReadIsSetAside() throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not lines".utf8).write(to: file)
        let lines = KeptLines(file: file)
        #expect(lines.lines.isEmpty)
        try lines.keep(kept("Leave the light on"))
        #expect(try Data(contentsOf: folder.appending(path: "Kept Lines.unreadable.json")) == Data("not lines".utf8))
        #expect(KeptLines(file: file).lines.count == 1)
    }

    /// The phone may be locked, say.
    @Test func aFileThatCantBeReadYetIsntWrittenOver() throws {
        let earlier = kept("I'll be home")
        try KeptLines(file: file).keep(earlier)
        let away = file.deletingPathExtension()
        try FileManager.default.moveItem(at: file, to: away)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let lines = KeptLines(file: file)
        #expect(throws: (any Error).self) { try lines.keep(kept("Leave the light on")) }

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: away, to: file)
        let line = kept("Leave the light on")
        try lines.keep(line)
        #expect(KeptLines(file: file).lines == [line, earlier])
    }

    // MARK: Keeping and removing

    @Test func linesKeptTogetherReplaceThoseOfThemKeptBefore() throws {
        let lines = KeptLines(file: file)
        let elsewhere = kept("Leave the light on", of: "tr2")
        try lines.keep(elsewhere)
        try lines.keep(kept("Leave the light on"))
        try lines.keep(kept("Long way down"))
        let both = kept("Leave the light on", "I'll be home")
        try lines.keep(both)
        #expect(lines.lines.map(\.text) == [both.text, "Long way down", "Leave the light on"])
        // Another song's stays, though it has the same words.
        #expect(lines.lines.last == elsewhere)
    }

    /// A chorus comes back before and after a verse.
    @Test func theSameLinesInAnotherOrderAreAnotherPassage() throws {
        let lines = KeptLines(file: file)
        try lines.keep(kept("Leave the light on", "I'll be home"))
        try lines.keep(kept("I'll be home", "Leave the light on", at: 80))
        #expect(lines.lines.count == 2)
    }

    @Test func removingALineTakesWhatItsPartOfAndUndoBringsItBack() throws {
        let lines = KeptLines(file: file)
        try lines.keep(kept("Leave the light on", of: "tr2"))
        try lines.keep(kept("Leave the light on", "I'll be home"))
        let before = lines.lines

        try lines.removeAll(with: "I'll be home", of: track())
        #expect(lines.lines.map(\.trackURI) == ["spotify:track:tr2"])
        #expect(!lines.isKept("Leave the light on", of: track()))
        #expect(lines.isKept("Leave the light on", of: track("tr2")))

        try lines.bringBack(before)
        #expect(lines.lines == before)
        #expect(lines.isKept("I'll be home", of: track()))
        #expect(KeptLines(file: file).lines == before)
    }

    /// Its menu says how many lines go with it.
    @Test func aLineCanBeInTwoPassages() throws {
        let lines = KeptLines(file: file)
        try lines.keep(kept("Leave the light on", "I'll be home"))
        try lines.keep(kept("I'll be home", "Long way down"))
        #expect(lines.passages(with: "I'll be home", of: track()).count == 2)
        #expect(lines.passages(with: "Long way down", of: track()).count == 1)
        #expect(lines.passages(with: "I'll be home", of: track("tr2")).isEmpty)
        #expect(lines.count == 4)
        try lines.removeAll(with: "I'll be home", of: track())
        #expect(lines.lines.isEmpty)
    }

    // MARK: Lines next to each other

    /// Five seconds apart.
    private func song(_ texts: String...) -> [LyricLine] {
        texts.enumerated().map { LyricLine(id: $0.offset, time: Double($0.offset) * 5, text: $0.element) }
    }

    private func keep(_ range: ClosedRange<Int>, in song: [LyricLine], _ lines: KeptLines) throws {
        let joined = KeptLine.joining(range, in: song, with: lines.lines(of: track()))
        try lines.keep(KeptLine(Array(song[joined]), of: track(), ink: nil))
    }

    @Test(arguments: [[1, 2], [2, 1]])
    func linesNextToEachOtherGoTogetherInTheOrderTheyreSung(order: [Int]) throws {
        let song = song("A", "B", "C", "D"), lines = KeptLines(file: file)
        for index in order { try keep(index...index, in: song, lines) }
        #expect(lines.lines.map(\.text) == ["B\nC"])
        #expect(lines.lines.first?.time == 5)
        #expect(KeptLines(file: file).lines == lines.lines)
    }

    @Test func aLineBetweenTwoJoinsThem() throws {
        let song = song("A", "B", "C", "D"), lines = KeptLines(file: file)
        try keep(0...0, in: song, lines)
        try keep(2...3, in: song, lines)
        #expect(lines.lines.map(\.text) == ["C\nD", "A"])
        try keep(1...1, in: song, lines)
        #expect(lines.lines.map(\.text) == ["A\nB\nC\nD"])
        #expect(lines.lines.first?.time == 0)
    }

    /// Some are from before they went together.
    @Test func neighborsBringTheirNeighbors() throws {
        let song = song("A", "B", "C"), lines = KeptLines(file: file)
        try lines.bringBack([kept("A", at: 0), kept("B", at: 5)])
        try keep(2...2, in: song, lines)
        #expect(lines.lines.map(\.text) == ["A\nB\nC"])
    }

    @Test func linesPulledOverSomeOfAPassageAddToIt() throws {
        let song = song("A", "B", "C", "D"), lines = KeptLines(file: file)
        try keep(0...1, in: song, lines)
        try keep(1...2, in: song, lines)
        #expect(lines.lines.map(\.text) == ["A\nB\nC"])
    }

    @Test func linesApartOrOfAnotherSongStayApart() throws {
        let song = song("A", "B", "C"), lines = KeptLines(file: file)
        try lines.keep(kept("B", of: "tr2"))
        try keep(0...0, in: song, lines)
        try keep(2...2, in: song, lines)
        #expect(lines.lines.map(\.text) == ["C", "A", "B"])
    }

    /// The words are kept wherever they come back, and shown so.
    @Test func aLineJoinsAChorusKeptWhereItWasSungBefore() throws {
        let song = song("Chorus", "Verse", "Other", "Chorus", "End"), lines = KeptLines(file: file)
        try keep(0...0, in: song, lines)
        try keep(4...4, in: song, lines)
        #expect(lines.lines.map(\.text) == ["Chorus\nEnd"])
        #expect(lines.lines.first?.time == 15)
    }

    @Test func aLineSungOverAndOverJoinsOnce() throws {
        let song = song("A", "Na na", "Na na", "Na na", "Na na", "B"), lines = KeptLines(file: file)
        try keep(2...2, in: song, lines)
        try keep(0...0, in: song, lines)
        #expect(lines.lines.map(\.text) == ["A\nNa na"])
        try keep(5...5, in: song, lines)
        #expect(lines.lines.map(\.text) == ["B", "A\nNa na"])
    }

    /// Its cover may not be in yet.
    @Test func aJoinedLineKeepsTheSongsColors() {
        let song = song("A", "B"), color = CoverInk(red: 0.9, green: 0.8, blue: 0.7), other = CoverInk(red: 0.1, green: 0.2, blue: 0.3)
        let first = KeptLine([song[0]], of: track(), ink: color, wash: CoverWash(color.card))
        let joined = KeptLine(song, of: track(), ink: nil, like: [kept("C"), first])
        #expect(joined.ink == color && joined.wash == first.wash)
        #expect(KeptLine(song, of: track(), ink: other, like: [first]).ink == other)
        #expect(KeptLine(song, of: track(), ink: nil).ink == nil)
    }

    @Test func aCardStartsWhereTheWordsSearchedForAre() throws {
        let line = kept("One", "Two", "Three", "Four", "Five", "Six")
        func shown(_ query: String) throws -> Substring { line.text[line.start(showing: try #require(line.ranges(of: query)))...] }
        #expect(try shown("one").hasPrefix("One"))
        #expect(try shown("three").hasPrefix("One"))
        #expect(try shown("four") == "Three\nFour\nFive\nSix")
        #expect(try shown("six") == "Five\nSix")
        #expect(line.start(showing: []) == line.text.startIndex)
    }

    @Test func aPassageGetsOnlySoLong() throws {
        let song = (0..<20).map { LyricLine(id: $0, time: Double($0), text: "Line \($0)") }, lines = KeptLines(file: file)
        for index in song.indices { try keep(index...index, in: song, lines) }
        #expect(lines.lines.map(\.parts.count) == [4, 8, 8])
        #expect(lines.count == 20)
    }

    // MARK: Taking one out

    @Test func removingOneLineLeavesTheOnesAroundIt() throws {
        let song = song("A", "B", "C", "D"), lines = KeptLines(file: file)
        try lines.keep(kept("Before", of: "tr2"))
        try keep(0...3, in: song, lines)
        let before = lines.lines
        try lines.removeLine("B", of: track(), in: song)
        #expect(lines.lines.map(\.text) == ["A", "C\nD", "Before"])
        #expect(lines.lines.map(\.time) == [0, 10, 12])
        try lines.removeLine("D", of: track(), in: song)
        #expect(lines.lines.map(\.text) == ["A", "C", "Before"])
        try lines.removeLine("A", of: track(), in: song)
        try lines.removeLine("C", of: track(), in: song)
        #expect(lines.lines.map(\.text) == ["Before"])
        try lines.bringBack(before)
        #expect(lines.lines == before)
    }

    /// Each is there by its words, once.
    @Test func whatsLeftIsntThereTwice() throws {
        let song = song("A", "B", "A", "C", "D"), lines = KeptLines(file: file)
        try keep(0...2, in: song, lines)
        try lines.removeLine("B", of: track(), in: song)
        #expect(lines.lines.map(\.text) == ["A"])
        try lines.bringBack([kept("C\nD"), kept("D\nB")])
        try lines.removeLine("B", of: track(), in: song)
        #expect(lines.lines.map(\.text) == ["C\nD"])
    }

    /// Its lyrics may have changed since.
    @Test func aLineCanGoFromAPassageThatIsntInTheLyrics() throws {
        let lines = KeptLines(file: file)
        try lines.keep(kept("A", "B", "C"))
        try lines.removeLine("A", of: track(), in: song("X", "Y"))
        #expect(lines.lines.map(\.text) == ["B\nC"])
        #expect(lines.lines.first?.time == 12)
    }

    // MARK: Words

    @Test func onlyWordsWithSpacesAroundThemStayWhole() {
        #expect("Leave the light on".wordRows == "Leave\nthe\nlight\non")
        #expect("夜の明かりを、消さないで".wordRows.isEmpty)
        #expect("夜のUnforgettable明かり Baby".unbrokenWords == ["Unforgettable", "Baby"])
    }

    @Test func aLineStartsFromTheSideItsFirstLetterDoes() {
        #expect("“שלום” I said".isRightToLeft)
        #expect(!"I said שלום".isRightToLeft)
        #expect("I said שלום".hasRightToLeft)
        #expect(!"1, 2, 3".isRightToLeft)
    }

    // MARK: Search

    @Test func searchFindsTheStartsOfWordsInAnyOrder() throws {
        let line = kept("Don’t leave the café light on")
        let found = try #require(line.ranges(of: "LIG don't cafe"))
        #expect(found.map { String(line.text[$0]) } == ["lig", "Don", "caf\u{e9}"])
        // Not in the middle of a word, not without all of them, and not for a single letter.
        #expect(line.ranges(of: "ight") == nil)
        #expect(line.ranges(of: "leave home") == nil)
        #expect(line.ranges(of: "l") == nil)
        #expect(line.ranges(of: " ") == nil)
    }

    @Test func searchFindsWordsInTextWithoutSpaces() throws {
        let line = kept("夜の明かりを消さないで")
        let found = try #require(line.ranges(of: "明かり"))
        #expect(found.map { String(line.text[$0]) } == ["明かり"])
    }

    @Test func searchKeepsTheNewestThreeAndTheirOriginalRanges() throws {
        let lines = KeptLines(file: file)
        let matches = (0..<4).map { kept("夜の明かり Don’t cafe\u{301} CAFÉ", of: "\($0)") }
        try lines.bringBack([kept("Don’t stop")] + matches)
        let query = " cafe\tdon't\n明か "
        for _ in 0..<2 {
            let results = lines.search(query)
            #expect(results.map(\.line) == Array(matches.prefix(3)))
            let hit = try #require(results.first)
            #expect(hit.ranges.map { String(hit.line.text[$0]) } == ["cafe\u{301}", "CAFÉ", "Don", "明か"])
        }
        try lines.remove(matches[0].id)
        #expect(lines.search(query).map(\.line) == Array(matches.dropFirst()))
        #expect(lines.search("d’you").isEmpty)
        #expect(lines.search("d c").count == 3)
    }

    @Test func searchesAndDailySelectionsFollowChangesAndUndo() throws {
        let lines = KeptLines(file: file)
        let day = Date.now
        let line = kept("A single line")
        #expect(lines.search("single").isEmpty)
        #expect(lines.todaysLine(on: day) == nil)
        try lines.keep(line)
        #expect(lines.search("single").first?.line == line)
        #expect(lines.todaysLine(on: day) == line)
        try lines.bringBack([])
        #expect(lines.search("single").isEmpty)
        #expect(lines.todaysLine(on: day) == nil)
    }

    // MARK: Today's line

    @Test func todaysLineCountsCharactersAndIgnoresEmptyRows() {
        let limit = kept(String(repeating: "明", count: 64))
        #expect(TodaysLine.of([limit]) == limit)
        #expect(TodaysLine.of([kept(""), kept("\n"), kept("One\nTwo\nThree"), kept(limit.text + "a")]) == nil)
        #expect(TodaysLine.of([kept("One\nTwo")]) != nil)
        let padded = kept("\nOne\n")
        #expect(TodaysLine.of([padded]) == padded)
    }

    @Test func todaysLineStaysForTheDayAndIsAnotherTheNext() throws {
        let long = kept(String(repeating: "la ", count: 30)), several = kept("One", "Two", "Three")
        let short = [kept("Leave the light on"), kept("I'll be home"), kept("Long way down")]
        let lines = [long, short[0], several, short[1], short[2]]
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: .now)
        let days = try (0..<3).map { try #require(calendar.date(byAdding: .day, value: $0, to: day)) }

        let shown = days.map { TodaysLine.of(lines, on: $0) }
        #expect(Set(shown) == Set(short))
        let evening = try #require(calendar.date(bySettingHour: 23, minute: 59, second: 0, of: day))
        #expect(TodaysLine.of(lines, on: evening) == shown[0])
        #expect(TodaysLine.of([long, several]) == nil)

        let store = KeptLines(file: file)
        try store.bringBack(lines)
        #expect(store.todaysLine(on: day) == shown[0])
        #expect(store.todaysLine(on: evening) == shown[0])
        #expect(store.todaysLine(on: days[1]) == shown[1])
    }
}

/// Lines of a song pulled aside with a finger: 40 points tall and 10 apart.
@MainActor
@Suite("Pulling lines aside")
struct LyricHoldTests {
    private let hold = LyricHold()

    init() {
        for index in 0..<8 { hold.frames[index] = CGRect(x: 0, y: CGFloat(index) * 50, width: 300, height: 40) }
    }

    @Test func aPullTakesInTheLinesDownToTheFinger() {
        hold.begin(1)
        hold.move(40, to: 70)
        #expect(hold.isSet)
        #expect(hold.pulled == 1...1)
        hold.move(40, to: 170)
        #expect(hold.pulled == 1...3)
        // Going back up lets go of them, but never of the first.
        hold.move(40, to: 5)
        #expect(hold.pulled == 1...1)
        // A verse is too much.
        hold.move(40, to: 390)
        #expect(hold.pulled == 1...4)
    }

    @Test func aPullCountsOnlyOnceItsFarEnough() {
        hold.begin(1)
        hold.move(20, to: 170)
        #expect(!hold.isSet)
        #expect(hold.pulled == 1...1)
        hold.move(40, to: 170)
        // A little back is still far enough, more isn't.
        hold.move(20, to: 170)
        #expect(hold.isSet)
        #expect(hold.pulled == 1...3)
        hold.move(10, to: 170)
        #expect(!hold.isSet)
        #expect(hold.pulled == 1...1)
        hold.end()
        #expect(hold.pulled == nil)
        #expect(!hold.isSet)
    }

    /// Whichever line's edge is nearer, as lines are of different heights.
    @Test func betweenTwoLinesTheNearerEdgeCounts() {
        hold.frames = [0: CGRect(x: 0, y: 0, width: 300, height: 120), 1: CGRect(x: 0, y: 140, width: 300, height: 30)]
        #expect(hold.line(at: 100) == 0)
        #expect(hold.line(at: 127) == 0)
        #expect(hold.line(at: 135) == 1)
        #expect(hold.line(at: 500) == 1)
    }
}
