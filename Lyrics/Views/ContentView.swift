import SwiftUI

struct ContentView: View {
    @ObservedObject private var auth = SpotifyAuthService.shared
    @ObservedObject private var coordinator = PlaybackCoordinator.shared

    var body: some View {
        Group {
            if Self.showsApp(auth) {
                AppShell(coordinator: coordinator, auth: auth)
            } else {
                LoginView(auth: auth)
            }
        }
        .animation(.easeInOut, value: auth.isAuthenticated)
        .preferredColorScheme(.dark)
    }

    /// Whether there's someone signed in, or the demo, rather than the sign-in screen.
    static func showsApp(_ auth: SpotifyAuthService) -> Bool {
        #if DEBUG
        if DemoSong.isActive { return true }
        #endif
        return auth.isAuthenticated
    }
}
