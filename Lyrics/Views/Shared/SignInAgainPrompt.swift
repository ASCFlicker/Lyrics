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
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.compactBrowseHeight) private var compactHeight
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        switch style {
        case .button:
            VStack(spacing: 10) {
                signInButton
                error
            }
        case .banner:
            if compactHeight || type.isAccessibilitySize {
                // A full banner would leave little or no room to scroll between it and the player.
                VStack(spacing: 4) {
                    signInButton
                        .accessibilityHint("Enables your Spotify library, playlists and search")
                    error
                }
            } else {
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
    }

    private var signInButton: some View {
        Button {
            auth.login()
        } label: {
            Label(
                auth.isAuthenticating ? "Connecting…" : buttonTitle,
                systemImage: "arrow.trianglehead.2.clockwise"
            )
            .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier(style == .banner ? "BrowseSignIn" : "PlayerSignIn")
        .disabled(auth.isAuthenticating)
    }

    private var buttonTitle: String {
        style == .banner && (compactHeight || type.isAccessibilitySize)
            ? "Sign in again" : "Sign in again to enable browsing"
    }

    @ViewBuilder
    private var error: some View {
        if let error = auth.lastError {
            Text(error)
                .font(.footnote)
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
                .multilineTextAlignment(style == .button ? .center : .leading)
        }
    }
}

extension View {
    /// Shows `SignInAgainPrompt` at the top of a browse page, above its content and below its
    /// title, while `auth` is missing a scope. Every page needs its own: a navigation stack's
    /// title bar doesn't move down for an inset around the stack, which would cover the title.
    func signInAgainBanner(_ auth: SpotifyAuthService) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if auth.needsReauthorization {
                SignInAgainPrompt(auth: auth, style: .banner)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
        }
    }
}
