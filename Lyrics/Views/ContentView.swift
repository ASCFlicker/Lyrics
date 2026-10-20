import SwiftUI

struct ContentView: View {
    @ObservedObject private var auth = SpotifyAuthService.shared
    @ObservedObject private var coordinator = PlaybackCoordinator.shared

    var body: some View {
        Group {
            if auth.isAuthenticated || isDemo {
                NowPlayingView(coordinator: coordinator, auth: auth)
            } else {
                LoginView(auth: auth)
            }
        }
        .animation(.easeInOut, value: auth.isAuthenticated)
        .preferredColorScheme(.dark)
    }

    private var isDemo: Bool {
        #if DEBUG
        DemoSong.isActive
        #else
        false
        #endif
    }
}
