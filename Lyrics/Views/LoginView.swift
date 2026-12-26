import SwiftUI

struct LoginView: View {
    @ObservedObject var auth: SpotifyAuthService
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 44

    private let spotifyGreen = Color(red: 0.11, green: 0.73, blue: 0.33)

    var body: some View {
        GeometryReader { geo in
            // Centered on the screen, scrolling only when the largest text sizes make it taller.
            ScrollView {
                Group {
                    if geo.size.width > geo.size.height {
                        HStack(spacing: 56) {
                            hero
                            actions
                        }
                    } else {
                        VStack(spacing: 40) {
                            hero
                            actions
                        }
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { backdrop }
    }

    /// The green mesh under the shade the app's other backdrops have, which keeps the text legible.
    private var backdrop: some View {
        MeshBackdrop(colors: MeshBackdrop.spotify)
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(BackdropShade.usual.top), .black.opacity(BackdropShade.usual.bottom)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
    }

    private var hero: some View {
        VStack(spacing: 18) {
            Image(systemName: "quote.bubble.fill")
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .glassEffect(.regular.tint(spotifyGreen.opacity(0.35)), in: .rect(cornerRadius: 28))
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Lyrics")
                    .font(.system(size: titleSize, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Synced, line-by-line lyrics for whatever you're playing on Spotify.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(BackdropShade.textOpacity(0.7, increasedContrast: contrast == .increased)))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 14) {
            Button {
                auth.login()
            } label: {
                HStack(spacing: 10) {
                    if auth.isAuthenticating {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(auth.isAuthenticating ? "Connecting…" : "Connect with Spotify")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: 300)
                .padding(.vertical, 6)
            }
            .buttonStyle(.greenProminent)
            .tint(spotifyGreen)
            .controlSize(.large)
            .disabled(auth.isAuthenticating || !Config.isConfigured)

            if !Config.isConfigured {
                notice("Add your Spotify Client ID to Config.plist before signing in.", tint: .orange)
            }

            if let error = auth.lastError {
                notice(error, tint: .red)
            }
        }
    }

    /// White text on tinted glass: red or orange text is too faint over the green.
    private func notice(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(tint.opacity(0.35)), in: .rect(cornerRadius: PlayerStyle.coverRadius))
            .frame(maxWidth: 300)
    }
}
