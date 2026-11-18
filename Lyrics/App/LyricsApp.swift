import SwiftUI

@main
struct LyricsApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        // One window, as a second would only follow the same song.
        Window("Lyrics", id: "lyrics") {
            RootView()
                .frame(minWidth: 360, minHeight: 440)
        }
        // The album art fills the window, title bar included.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 680)
        .commands {
            CommandMenu("Playback") {
                PlaybackCommands(coordinator: .shared, auth: .shared)
            }
            CommandGroup(after: .windowArrangement) {
                LyricsMiniWindowCommand(controller: .shared)
            }
        }
        #else
        WindowGroup {
            RootView()
        }
        #endif
    }
}

/// The app, or nothing while it's only hosting unit tests, so a test run doesn't sign in, poll
/// Spotify or fetch lyrics.
private struct RootView: View {
    static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        if Self.isHostingTests {
            Color.clear
        } else {
            ContentView()
                #if os(macOS)
                .onAppear {
                    // The floating lyrics' Open Lyrics button reopens this window if it was closed.
                    LyricsMiniWindowController.shared.openMainWindow = { [openWindow] in openWindow(id: "lyrics") }
                }
                #endif
        }
    }
}

#if os(macOS)
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !RootView.isHostingTests else { return }
        // The floating lyrics come back if they were up when the app quit.
        MainActor.assumeIsolated { LyricsMiniWindowController.shared.restoreIfNeeded() }
    }

    /// Closing the window quits, since there's nothing left to show, unless the floating
    /// lyrics are still up.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !LyricsMiniWindowController.shared.isShown }
    }
}

/// The Playback menu, with Music's shortcuts.
private struct PlaybackCommands: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService

    var body: some View {
        Group {
            Button(coordinator.isPlaying ? "Pause" : "Play") { coordinator.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
            Divider()
            Button("Next") { coordinator.skipToNext() }
                .keyboardShortcut(.rightArrow)
            Button("Previous") { coordinator.skipToPrevious() }
                .keyboardShortcut(.leftArrow)
        }
        .disabled(coordinator.track == nil || !auth.canControlPlayback)
    }
}
#endif
