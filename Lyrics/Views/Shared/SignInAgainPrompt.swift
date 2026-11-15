import SwiftUI

/// Asks people signed in before the app's newer scopes existed to sign in again, which grants
/// them all at once. Under Now Playing's controls it replaces them while playback control is
/// missing; along the top of the browse sections it shows while any scope is.
struct SignInAgainPrompt: View {
    enum Style {
        /// A single glass button, under the player.
        case button
        /// A short explanation and the button, across the top of a screen.
        case banner
    }

    @ObservedObject var auth: SpotifyAuthService
    var style: Style = .button

    var body: some View {
        switch style {
        case .button:
            VStack(spacing: 10) {
                signInButton
                error
            }
        case .banner:
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in again to browse your Spotify library, playlists and search.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                signInButton
                error
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }

    private var signInButton: some View {
        Button {
            auth.login()
        } label: {
            Label(
                auth.isAuthenticating ? "Connecting…" : "Sign in again to enable browsing",
                systemImage: "arrow.trianglehead.2.clockwise"
            )
            .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.glass)
        .disabled(auth.isAuthenticating)
    }

    @ViewBuilder
    private var error: some View {
        if let error = auth.lastError {
            Text(error)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(style == .button ? .center : .leading)
        }
    }
}
