import SwiftUI

/// The Account section: who's signed in, and logging out. It used to be a menu beside the
/// song on Now Playing, where the device button sits now.
struct AccountView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @State private var confirmsLogout = false

    var body: some View {
        let summary = AccountSummary(name: coordinator.accountName)
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(summary.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }

            Section {
                Button("Log Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    confirmsLogout = true
                }
                .foregroundStyle(.red)
            } footer: {
                Text("Logging out stops following what Spotify plays here. Spotify keeps playing on your devices.")
            }
        }
        .navigationTitle("Account")
        .confirmationDialog("Log out of Spotify?", isPresented: $confirmsLogout, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) {
                AccountSummary.logOut(coordinator: coordinator, auth: auth)
            }
        }
    }
}

/// What the Account section says about who's signed in, and logging out.
struct AccountSummary: Equatable {
    let title: String
    let subtitle: String

    init(name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            // The name loads with the first poll, so it can be missing for a moment.
            title = "Spotify account"
            subtitle = "Signed in"
        } else {
            title = trimmed
            subtitle = "Signed in to Spotify"
        }
    }

    /// Stops following playback, then signs out, which brings back the sign-in screen.
    @MainActor
    static func logOut(coordinator: PlaybackCoordinator, auth: SpotifyAuthService) {
        coordinator.stop()
        auth.logout()
    }
}
