import SwiftUI

struct LoginView: View {
    @ObservedObject var auth: SpotifyAuthService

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
        .background { MeshBackdrop(colors: MeshBackdrop.spotify) }
    }

    private var hero: some View {
        VStack(spacing: 18) {
            Image(systemName: "quote.bubble.fill")
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .glassEffect(.regular.tint(spotifyGreen.opacity(0.35)), in: .rect(cornerRadius: 28))

            VStack(spacing: 8) {
                Text("Lyrics")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Synced, line-by-line lyrics for whatever you're playing on Spotify.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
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
            .buttonStyle(.glassProminent)
            .tint(spotifyGreen)
            .controlSize(.large)
            .disabled(auth.isAuthenticating || !Config.isConfigured)

            if !Config.isConfigured {
                Text("Add your Spotify Client ID to Config.plist before signing in.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }

            if let error = auth.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
        }
    }
}
