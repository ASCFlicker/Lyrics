import Combine
import Foundation
import OSLog

/// Something this app saved to the library or removed from it.
struct LibraryChange: Equatable {
    let uris: [String]
    let saved: Bool
}

/// "Is this in my library?" and "save / remove it", for any Spotify URI (songs, albums,
/// podcasts, episodes, artists, playlists), through the generic `/me/library` calls. Answers
/// are cached, so the like button and save buttons don't ask Spotify again for something
/// they've just shown, and checks for many URIs are sent 40 at a time.
///
///     let saved = LibraryStore.shared.savedState(for: uri)   // cached; nil = not known yet
///     try await LibraryStore.shared.isSaved(uri)             // asks Spotify if not cached
///     try await LibraryStore.shared.toggleSaved(uri)         // returns the new state
///
/// Views can observe it: `savedStates` changes as answers come in, and `revision` goes up
/// after every save or removal. `changes` says what each one was, for the library's lists.
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    /// Known answers, by URI.
    @Published private(set) var savedStates: [String: Bool] = [:]
    /// Goes up after each successful save or removal.
    @Published private(set) var revision = 0
    /// Each successful save or removal, sent just before `revision` goes up.
    let changes = PassthroughSubject<LibraryChange, Never>()

    /// How many answers to keep; the oldest go first.
    nonisolated static let cacheLimit = 500

    private let api: SpotifyAPI
    private let isDemo: Bool
    private let currentSignIn: @MainActor () -> Int?
    /// URIs in the order their answers arrived, for trimming the cache.
    private var cacheOrder: [String] = []
    /// Checks in flight, so asking twice for the same URI sends one request.
    private var pending: [String: Task<Void, Error>] = [:]
    /// Bumped on `clear()` so checks already in flight don't repopulate after sign-out.
    private(set) var generation = 0
    /// Goes up for a URI each time `setSaved` changes it, so a check sent before the change
    /// doesn't overwrite it with the answer from before.
    private var writeStamps: [String: Int] = [:]
    /// How many saves or removals of each URI are on their way to Spotify.
    private var writesInFlight: [String: Int] = [:]
    /// The last save or removal of each URI on its way, which the next one waits for, so they
    /// reach Spotify in the order they were made.
    private var lastWrites: [String: Task<Void, Error>] = [:]
    /// What Spotify last had for each URI being changed (`nil` inside when that isn't known), to
    /// go back to if the change fails.
    private var confirmedStates: [String: Bool?] = [:]
    private let logger = Logger(subsystem: "lyrics.app", category: "LibraryStore")

    init(api: SpotifyAPI = .shared, isDemo: Bool? = nil, currentSignIn: (@MainActor () -> Int?)? = nil) {
        self.api = api
        self.currentSignIn = currentSignIn ?? { api === SpotifyAPI.shared ? SpotifyAuthService.shared.currentSignIn : nil }
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    // MARK: Reading

    /// The cached answer, or `nil` when it isn't known yet. Call `refresh` or `isSaved` to ask.
    func savedState(for uri: String) -> Bool? {
        savedStates[uri]
    }

    /// A save or removal of `uri` is on its way to Spotify.
    func isChanging(_ uri: String) -> Bool {
        writesInFlight[uri, default: 0] > 0
    }

    /// Whether `uri` is in the library, asking Spotify if the answer isn't cached.
    func isSaved(_ uri: String) async throws -> Bool {
        try await refresh([uri])
        return savedStates[uri] ?? false
    }

    /// Asks Spotify about every URI in `uris` that isn't cached or already being asked about,
    /// 40 per request, and waits for all of them. `force` asks about the cached ones too, for
    /// something that may have changed in Spotify.
    func refresh(_ uris: [String], force: Bool = false) async throws {
        var seen = Set<String>()
        let unique = uris.filter { seen.insert($0).inserted }
        let missing = unique.filter { (force || savedStates[$0] == nil) && pending[$0] == nil }

        if !missing.isEmpty {
            if isDemo {
                rememberDemo(missing.filter { savedStates[$0] == nil })
            } else {
                for chunk in missing.chunked(into: SpotifyAPI.libraryURIsPerRequest) {
                    // A save or removal made while this is on its way is newer.
                    let asked = snapshot()
                    let task = Task { [api] in
                        // A retry immediately after this task returns must start a new check.
                        // clear() already dropped this task if the account changed meanwhile.
                        defer {
                            if asked.generation == self.generation {
                                for uri in chunk { self.pending[uri] = nil }
                            }
                        }
                        let answers = try await api.libraryContains(chunk)
                        let current = zip(chunk, answers).filter { self.isCurrent($0.0, asOf: asked) }
                        self.remember(current.map(\.0), answers: current.map(\.1))
                    }
                    for uri in chunk { pending[uri] = task }
                }
            }
        }

        var tasks: [Task<Void, Error>] = []
        for uri in unique {
            if let task = pending[uri], !tasks.contains(task) { tasks.append(task) }
        }
        for task in tasks {
            try await task.value
        }
    }

    /// Records answers learned some other way, such as songs that came back from Liked Songs.
    /// `asked` is the `snapshot()` from when they were asked for: anything saved or removed
    /// since then keeps its newer state.
    func remember(_ uris: [String], saved: Bool, asOf asked: Snapshot? = nil) {
        let current = asked.map { asked in uris.filter { isCurrent($0, asOf: asked) } } ?? uris
        remember(current, answers: Array(repeating: saved, count: current.count))
    }

    /// Where saves and removals stand when a question goes out, to tell later whether its
    /// answer is still current.
    struct Snapshot {
        fileprivate let generation: Int
        fileprivate let stamps: [String: Int]
        /// On their way right then, so the answer may be from before or after them.
        fileprivate let changing: Set<String>
    }

    func snapshot() -> Snapshot {
        Snapshot(generation: generation, stamps: writeStamps, changing: Set(writesInFlight.keys))
    }

    private func isCurrent(_ uri: String, asOf asked: Snapshot) -> Bool {
        asked.generation == generation && !asked.changing.contains(uri)
            && asked.stamps[uri, default: 0] == writeStamps[uri, default: 0]
    }

    // MARK: Changing

    /// Saves `uri` if it isn't in the library and removes it if it is. Shows the new state
    /// straight away and puts it back if Spotify refuses. Returns the new state.
    @discardableResult
    func toggleSaved(_ uri: String) async throws -> Bool {
        let generation = generation
        let isSaved = try await isSaved(uri)
        guard generation == self.generation else { throw CancellationError() }
        try await setSaved(!isSaved, uris: [uri])
        return !isSaved
    }

    /// Saves or removes `uris`, 40 per request, showing the change straight away and putting
    /// back whatever Spotify refused. Waits for earlier changes to the same URIs first.
    func setSaved(_ saved: Bool, uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        var seen = Set<String>()
        let uris = uris.filter { seen.insert($0).inserted }
        for uri in uris {
            if writesInFlight[uri] == nil { confirmedStates[uri] = .some(savedStates[uri]) }
            writeStamps[uri, default: 0] += 1
            writesInFlight[uri, default: 0] += 1
        }
        let generation = generation
        let stamps = uris.map { writeStamps[$0, default: 0] }
        remember(uris, saved: saved)
        guard !isDemo else {
            writesEnded(uris)
            noteChange(LibraryChange(uris: uris, saved: saved))
            return
        }
        let earlier = uris.compactMap { lastWrites[$0] }
        let signIn = currentSignIn()
        // Not tied to the caller's task: a change made on a page that closes still goes out.
        let write = Task {
            for write in earlier { _ = try? await write.value }
            var done = 0
            do {
                for chunk in uris.chunked(into: SpotifyAPI.libraryURIsPerRequest) {
                    // Signed out meanwhile: this one was for the account before.
                    guard generation == self.generation else { throw CancellationError() }
                    // Or while the request waited for a token.
                    try await SpotifyAPI.$expectedSignIn.withValue(signIn) {
                        if saved {
                            try await api.saveToLibrary(chunk)
                        } else {
                            try await api.removeFromLibrary(chunk)
                        }
                    }
                    guard generation == self.generation else { return }
                    done += chunk.count
                    for uri in chunk { confirmedStates[uri] = .some(saved) }
                }
            } catch {
                logger.error("Library \(saved ? "save" : "remove", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                guard generation == self.generation else { throw error }
                for (uri, stamp) in zip(uris, stamps).dropFirst(done) where writeStamps[uri] == stamp {
                    // A newer change to it isn't undone; that one is still to be answered.
                    restoreConfirmed(uri)
                }
                writesEnded(uris)
                if done > 0 { noteChange(LibraryChange(uris: Array(uris.prefix(done)), saved: saved)) }
                throw error
            }
            writesEnded(uris)
            noteChange(LibraryChange(uris: uris, saved: saved))
        }
        for uri in uris { lastWrites[uri] = write }
        try await write.value
    }

    private func restoreConfirmed(_ uri: String) {
        if let state = confirmedStates[uri] ?? nil {
            savedStates[uri] = state
        } else {
            savedStates[uri] = nil
            cacheOrder.removeAll { $0 == uri }
        }
    }

    private func writesEnded(_ uris: [String]) {
        for uri in uris {
            let left = writesInFlight[uri, default: 1] - 1
            writesInFlight[uri] = left > 0 ? left : nil
            guard left <= 0 else { continue }
            lastWrites[uri] = nil
            confirmedStates[uri] = nil
        }
    }

    private func noteChange(_ change: LibraryChange) {
        changes.send(change)
        revision += 1
    }

    /// Forgets every answer, as after signing out.
    func clear() {
        generation += 1
        for task in pending.values { task.cancel() }
        pending = [:]
        savedStates = [:]
        cacheOrder = []
        writeStamps = [:]
        writesInFlight = [:]
        lastWrites = [:]
        confirmedStates = [:]
    }

    // MARK: Cache

    /// The demo's answers: the artists in its library are followed and its Liked Songs liked, and
    /// nothing else is saved, so liking and saving can be tried.
    private func rememberDemo(_ uris: [String]) {
        #if DEBUG
        let saved = Set(LibraryDemo.artists?.items.map(\.uri) ?? [])
            .union(LibraryDemo.likedSongs?.items.map(\.track.playURI) ?? [])
        #else
        let saved = Set<String>()
        #endif
        remember(uris, answers: uris.map(saved.contains))
    }

    private func remember(_ uris: [String], answers: [Bool]) {
        guard !uris.isEmpty else { return }
        var states = savedStates
        for (uri, answer) in zip(uris, answers) {
            if states.updateValue(answer, forKey: uri) == nil {
                cacheOrder.append(uri)
            }
        }
        if cacheOrder.count > Self.cacheLimit {
            let overflow = cacheOrder.count - Self.cacheLimit
            for uri in cacheOrder.prefix(overflow) { states[uri] = nil }
            cacheOrder.removeFirst(overflow)
        }
        savedStates = states
    }
}

private extension Array {
    /// Consecutive slices of at most `size` elements.
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: Swift.max(1, size)).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
