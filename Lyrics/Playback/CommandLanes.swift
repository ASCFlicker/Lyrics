import Foundation

/// Keeps playback commands of one kind in order. Spotify doesn't promise to apply requests in the
/// order they're sent, so while a command is on its way, the next of its kind waits for it, and
/// only the newest does: after Pause, Play, Pause in quick succession, the last tap decides.
/// Kinds don't wait for each other, so a stalled volume request doesn't hold up Pause.
@MainActor
final class CommandLanes {
    enum Lane: Hashable {
        case playPause, seek, shuffle, repeatMode, volume
    }

    private var busy: Set<Lane> = []
    private var waiting: [Lane: @MainActor () async -> Void] = [:]

    /// Runs `command` now, or once the one on its way in `lane` ends. Returns whether it took the
    /// place of one that was waiting, which then never runs.
    @discardableResult
    func run(in lane: Lane, _ command: @escaping @MainActor () async -> Void) -> Bool {
        guard !busy.contains(lane) else {
            return waiting.updateValue(command, forKey: lane) != nil
        }
        busy.insert(lane)
        Task {
            await command()
            while let next = waiting.removeValue(forKey: lane) {
                await next()
            }
            busy.remove(lane)
        }
        return false
    }

    /// Drops the commands still waiting, as after logging out. Returns how many there were.
    @discardableResult
    func dropWaiting() -> Int {
        defer { waiting = [:] }
        return waiting.count
    }
}
