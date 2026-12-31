import Foundation

private struct Case {
    let name: String
    let records: [LRCLIBRecord]
    let isNonLatin: Bool
    let repeats: Int
}

private func makeSynced(lines count: Int, prefix: String, nonLatin: Bool) -> String {
    (0..<count).map { i in
        let sec = i * 3
        let time = String(format: "[%02d:%02d.25]", sec / 60, sec % 60)
        if nonLatin {
            return "\(time)\(prefix) 비가 내리는 밤 너를 기다려 \(i)"
        }
        return "\(time)\(prefix) I left the porch light burning line \(i)"
    }.joined(separator: "\n")
}

private func makePlain(lines count: Int, prefix: String, nonLatin: Bool) -> String {
    (0..<count).map { i in
        if nonLatin {
            return "\(prefix) 비가 내리는 밤 너를 기다려 \(i)"
        }
        return "\(prefix) I left the porch light burning line \(i)"
    }.joined(separator: "\n")
}

private func rec(
    _ index: Int,
    instrumental: Bool = false,
    plain: String? = nil,
    synced: String? = nil
) -> LRCLIBRecord {
    LRCLIBRecord(
        trackName: "Song",
        artistName: "Artist",
        albumName: "Album \(index)",
        duration: 200,
        instrumental: instrumental,
        plainLyrics: plain,
        syncedLyrics: synced
    )
}

private let latinSynced40 = makeSynced(lines: 40, prefix: "EN", nonLatin: false)
private let latinSyncedAlt40 = makeSynced(lines: 40, prefix: "EN2", nonLatin: false)
private let koreanSynced40 = makeSynced(lines: 40, prefix: "KO", nonLatin: true)
private let koreanSyncedAlt40 = makeSynced(lines: 40, prefix: "KO2", nonLatin: true)
private let latinPlain40 = makePlain(lines: 40, prefix: "ENP", nonLatin: false)
private let latinPlainAlt40 = makePlain(lines: 40, prefix: "ENP2", nonLatin: false)
private let koreanPlain40 = makePlain(lines: 40, prefix: "KOP", nonLatin: true)
private let noteOnlySynced = (0..<12).map { i in String(format: "[%02d:%02d.00]♪ ♫", (i * 5) / 60, (i * 5) % 60) }.joined(separator: "\n")
private let malformedSynced = "[ar:Artist]\n[ti:Song]\nnot a timestamp\n[99:xx.00]broken\n[00:10.00]   "

private func makeCases() -> [Case] {
    let normalLatin1 = [rec(0, plain: latinPlain40, synced: latinSynced40)]
    let normalLatin2 = [
        rec(0, plain: latinPlain40, synced: latinSynced40),
        rec(1, plain: koreanPlain40, synced: koreanSynced40),
    ]
    let normalLatin3 = [
        rec(0, plain: koreanPlain40, synced: koreanSynced40),
        rec(1, plain: latinPlain40, synced: latinSynced40),
        rec(2, plain: latinPlainAlt40, synced: latinSyncedAlt40),
    ]
    let normalNonLatin1 = [rec(0, plain: koreanPlain40, synced: koreanSynced40)]
    let normalNonLatin3Early = [
        rec(0, plain: koreanPlain40, synced: koreanSynced40),
        rec(1, plain: latinPlain40, synced: latinSynced40),
        rec(2, plain: latinPlainAlt40, synced: latinSyncedAlt40),
    ]
    let normalNonLatin3Fallback = [
        rec(0, plain: latinPlain40, synced: latinSynced40),
        rec(1, plain: latinPlainAlt40, synced: latinSyncedAlt40),
        rec(2, plain: latinPlain40, synced: latinSynced40),
    ]
    let normalSyncedBeatsPlain3 = [
        rec(0, plain: latinPlain40),
        rec(1, plain: latinPlainAlt40, synced: latinSynced40),
        rec(2, plain: koreanPlain40),
    ]

    let manyNonLatinEarly12 = [
        rec(0, plain: koreanPlain40, synced: koreanSynced40),
    ] + (1..<12).map { i in
        i.isMultiple(of: 2)
            ? rec(i, plain: latinPlain40, synced: latinSynced40)
            : rec(i, plain: koreanPlain40, synced: i == 5 ? koreanSyncedAlt40 : nil)
    }

    let manyNonLatinMid12: [LRCLIBRecord] = [
        rec(0, plain: latinPlain40, synced: latinSynced40),
        rec(1, plain: latinPlain40, synced: noteOnlySynced),
        rec(2, plain: latinPlain40, synced: malformedSynced),
        rec(3, plain: latinPlainAlt40),
        rec(4, plain: koreanPlain40, synced: koreanSynced40),
    ] + (5..<12).map { i in
        rec(i, plain: latinPlain40, synced: i.isMultiple(of: 2) ? latinSyncedAlt40 : koreanSyncedAlt40)
    }

    let manyLatinMajority12: [LRCLIBRecord] = (0..<12).map { i in
        switch i {
        case 0, 1, 2, 3, 4, 5, 6, 7:
            return rec(i, plain: latinPlain40, synced: i == 0 ? latinSynced40 : latinSyncedAlt40)
        default:
            return rec(i, plain: koreanPlain40, synced: koreanSynced40)
        }
    }

    let manyLatinMixedPlain12: [LRCLIBRecord] = [
        rec(0, plain: latinPlain40, synced: latinSynced40)
    ] + (1..<12).map { i in
        rec(i, plain: i.isMultiple(of: 2) ? latinPlain40 : koreanPlain40)
    }

    let manyPlainInstrumentalFirst12: [LRCLIBRecord] = [
        rec(0, instrumental: true, plain: latinPlain40)
    ] + (1..<12).map { i in
        rec(i, plain: i.isMultiple(of: 2) ? latinPlain40 : koreanPlain40)
    }

    let manyPlainOnly12: [LRCLIBRecord] = (0..<12).map { i in
        if i < 8 {
            return rec(i, plain: i == 0 ? latinPlain40 : latinPlainAlt40)
        }
        return rec(i, plain: koreanPlain40)
    }

    let manyMalformedAndNotes12: [LRCLIBRecord] = [
        rec(0, synced: malformedSynced),
        rec(1, synced: noteOnlySynced),
        rec(2, plain: "   \n\t  ", synced: malformedSynced),
        rec(3, instrumental: true),
        rec(4, plain: koreanPlain40, synced: koreanSynced40),
    ] + (5..<12).map { i in
        rec(i, plain: latinPlain40, synced: latinSynced40)
    }

    return [
        Case(name: "normal_latin_1", records: normalLatin1, isNonLatin: false, repeats: 500),
        Case(name: "normal_latin_2", records: normalLatin2, isNonLatin: false, repeats: 400),
        Case(name: "normal_latin_3", records: normalLatin3, isNonLatin: false, repeats: 300),
        Case(name: "normal_nonlatin_1", records: normalNonLatin1, isNonLatin: true, repeats: 500),
        Case(name: "normal_nonlatin_3_early", records: normalNonLatin3Early, isNonLatin: true, repeats: 300),
        Case(name: "normal_nonlatin_3_fallback", records: normalNonLatin3Fallback, isNonLatin: true, repeats: 300),
        Case(name: "normal_synced_beats_plain_3", records: normalSyncedBeatsPlain3, isNonLatin: false, repeats: 300),
        Case(name: "many_nonlatin_early_12", records: manyNonLatinEarly12, isNonLatin: true, repeats: 100),
        Case(name: "many_nonlatin_mid_12", records: manyNonLatinMid12, isNonLatin: true, repeats: 100),
        Case(name: "many_latin_majority_12", records: manyLatinMajority12, isNonLatin: false, repeats: 100),
        Case(name: "many_latin_mixed_plain_12", records: manyLatinMixedPlain12, isNonLatin: false, repeats: 150),
        Case(name: "many_plain_instrumental_first_12", records: manyPlainInstrumentalFirst12, isNonLatin: false, repeats: 200),
        Case(name: "many_plain_only_12", records: manyPlainOnly12, isNonLatin: false, repeats: 150),
        Case(name: "many_malformed_and_notes_12", records: manyMalformedAndNotes12, isNonLatin: true, repeats: 100),
    ]
}

@main
struct ProviderChoiceBenchmark {
    static func main() {
        let cases = makeCases()
        for c in cases {
            let expected = LyricsService.bestLines(in: c.records, isNonLatin: c.isNonLatin)
            let expectedHash = signature(expected)
            // Warmup
            for _ in 0..<5 {
                _ = LyricsService.bestLines(in: c.records, isNonLatin: c.isNonLatin)
            }
            var cpuSamples: [Double] = []
            for _ in 0..<9 {
                var check = 0
                let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                for _ in 0..<c.repeats {
                    let result = autoreleasepool {
                        LyricsService.bestLines(in: c.records, isNonLatin: c.isNonLatin)
                    }
                    check &+= result?.count ?? 0
                }
                let elapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
                precondition(check == (expected?.count ?? 0) * c.repeats)
                cpuSamples.append(Double(elapsed) / Double(c.repeats) / 1_000_000)
            }
            cpuSamples.sort()
            let medianMs = cpuSamples[4]
            let minMs = cpuSamples[0]
            let maxMs = cpuSamples[8]
            print(String(
                format: "%-32s  median=%7.4f ms  [%.4f..%.4f]  sig=%@",
                (c.name as NSString).utf8String!,
                medianMs,
                minMs,
                maxMs,
                expectedHash
            ))
        }
    }

    private static func signature(_ lines: [LyricLine]?) -> String {
        guard let lines else { return "nil" }
        let first = lines.first?.text ?? ""
        let synced = lines.first?.isSynced == true ? "S" : "P"
        return "\(synced):\(lines.count):\(first)"
    }
}
