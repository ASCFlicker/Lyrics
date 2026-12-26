import SwiftUI

@main
struct LyricsApp: App {
    nonisolated static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.processName == "xctest"

    #if os(macOS)
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        // One window, as a second would only follow the same song.
        Window("Lyrics", id: "lyrics") {
            RootView()
                .modifier(MinimumWindowContent())
        }
        // The album art fills the window, title bar included.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 680)
        .commands {
            CommandMenu("Playback") {
                PlaybackCommands(coordinator: .shared, auth: .shared)
            }
            FloatingLyricsCommands()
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
    var body: some View {
        if LyricsApp.isHostingTests {
            Color.clear
        } else {
            ContentView()
        }
    }
}

#if os(macOS)
/// How small the window gets: a floor for the whole app, or more where what's in it needs more.
/// Now Playing asks for its own width beside the sidebar, so the window grows if the sidebar
/// opens in a narrow one. A minimum set on the app with `frame` would hide that from the window.
struct MinimumWindowContent: ViewModifier {
    static let size = CGSize(width: 360, height: 440)

    func body(content: Content) -> some View {
        ZStack {
            Color.clear
                .frame(minWidth: Self.size.width, minHeight: Self.size.height)
            content
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !LyricsApp.isHostingTests else { return }
        // The floating lyrics come back if they were up when the app quit.
        MainActor.assumeIsolated {
            LyricsMiniWindowController.shared.restoreIfNeeded()
            // They may be all that comes back: a Mac that reopens windows as they were leaves the
            // app's own window closed, and otherwise that's what starts following Spotify.
            if LyricsMiniWindowController.shared.isShown, ContentView.showsApp(SpotifyAuthService.shared) {
                PlaybackCoordinator.shared.start()
            }
            TextCursorShortcut.install()
        }
    }

    /// Closing the window quits, since there's nothing left to show, unless the floating
    /// lyrics are still up.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !LyricsMiniWindowController.shared.isShown }
    }

    /// Songs held in Up Next need the app, so Spotify gets the first of them before it goes.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard !LyricsApp.isHostingTests, UpNext.shared.needsHandOffBeforeQuitting else { return .terminateNow }
            Task { @MainActor in
                await UpNext.shared.handOffBeforeQuitting()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}

/// The Window menu's Floating Lyrics item. It also gives the floating lyrics a way to open the
/// app's window: menus are made at launch, even when only the floating lyrics come back.
private struct FloatingLyricsCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = LyricsMiniWindowController.shared.openMainWindow = { [openWindow] in openWindow(id: "lyrics") }
        CommandGroup(after: .windowArrangement) {
            LyricsMiniWindowCommand(controller: .shared)
        }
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

/// ⌘→ and ⌘← skip songs, as in Music, but in a text field they move the cursor to the end or
/// start of the line. The menu gets shortcuts before the field does (and keeps them even while
/// its items are disabled), so these keys go to the field first.
enum TextCursorShortcut {
    @MainActor private static var monitor: Any?

    @MainActor
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard let editor = event.window?.firstResponder as? NSTextView, editor.isEditable,
                      movesCursor(keyCode: event.keyCode, modifiers: event.modifierFlags)
                else { return false }
                editor.keyDown(with: event)
                return true
            }
            return handled ? nil : event
        }
    }

    /// Whether a key press is ⌘← or ⌘→, with no other modifier.
    nonisolated static func movesCursor(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let leftArrow: UInt16 = 123, rightArrow: UInt16 = 124
        return (keyCode == leftArrow || keyCode == rightArrow)
            && modifiers.intersection([.command, .shift, .option, .control]) == .command
    }
}
#endif
