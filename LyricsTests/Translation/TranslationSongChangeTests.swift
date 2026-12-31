#if os(macOS)
import AppKit
import NaturalLanguage
import SwiftUI
import Testing
@testable import Lyrics

/// The song Now Playing shows, as the coordinator changes it.
@MainActor
private final class Song: ObservableObject {
    @Published var lines: [LyricLine] = []
    @Published var trackID: String?
    @Published var languages: [Int: NLLanguage] = [:]
    @Published var model: LyricsTranslation.Model?
    @Published var translated = TranslatedLyrics()
}

private struct Host: View {
    @ObservedObject var song: Song

    var body: some View {
        Color.black
            .modifier(LyricsTranslationModifier(lines: song.lines, trackID: song.trackID, languages: song.languages,
                                                model: song.model, preferred: song.model ?? .fast,
                                                currentIndex: { 0 }, translated: $song.translated))
    }
}

/// Translates real songs on device with the Translation framework, so it needs a Mac with
/// Traditional Chinese to English installed; elsewhere it passes without checking.
@MainActor
@Suite("Translation across song changes", .serialized)
struct TranslationSongChangeTests {
    static let first = ["我們走在雨裡", "城市的燈火閃爍", "你的笑容像星光", "我不想醒來"]
    static let second = ["月亮升起來了", "海浪輕輕拍打", "我們一起唱歌", "時間停下來吧"]

    private func lines(_ texts: [String]) -> [LyricLine] {
        texts.enumerated().map { LyricLine(id: $0, time: TimeInterval($0 * 4), text: $1) }
    }

    private func translated(_ song: Song, trackID: String) async -> Bool {
        for _ in 0..<300 {
            if song.translated.trackID == trackID, !song.translated.lines.isEmpty, song.translated.pending.isEmpty {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func play(_ texts: [String], on song: Song, modelGoesNil: Bool) async throws -> String {
        let trackID = "song-change-test-\(UUID().uuidString)"
        // As the coordinator does it: the last song's lyrics go, then this one's arrive.
        song.trackID = trackID
        song.lines = []
        song.languages = [:]
        let model = song.model ?? .fast
        if modelGoesNil { song.model = nil }
        try await Task.sleep(for: .milliseconds(200))
        let lines = lines(texts)
        song.lines = lines
        song.languages = Romanizer.lineLanguages(of: lines)
        if modelGoesNil {
            // Now Playing works out which models can translate the new song.
            try await Task.sleep(for: .milliseconds(200))
        }
        song.model = model
        return trackID
    }

    @Test(arguments: [false, true])
    func nextSongInTheSameLanguageTranslates(modelGoesNil: Bool) async throws {
        guard await LyricsTranslation.canTranslate(Locale.Language(identifier: "zh-Hant"), with: .fast) else { return }
        let song = Song()
        song.model = .fast
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Host(song: song))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let first = try await play(Self.first, on: song, modelGoesNil: false)
        #expect(await translated(song, trackID: first))
        let second = try await play(Self.second, on: song, modelGoesNil: modelGoesNil)
        #expect(await translated(song, trackID: second), "The second song's lines are still waiting: \(song.translated.pending.count)")
        let third = try await play(Self.first.reversed(), on: song, modelGoesNil: modelGoesNil)
        #expect(await translated(song, trackID: third))
    }
}
#endif
