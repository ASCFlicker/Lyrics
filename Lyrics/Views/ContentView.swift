import SwiftUI

struct ContentView: View {
    @ObservedObject private var auth = SpotifyAuthService.shared
    @ObservedObject private var coordinator = PlaybackCoordinator.shared

    var body: some View {
        Group {
            if auth.isAuthenticated {
                NowPlayingView(coordinator: coordinator, auth: auth)
            } else {
                LoginView(auth: auth)
            }
        }
        .animation(.easeInOut, value: auth.isAuthenticated)
        .preferredColorScheme(.dark)
    }
}
