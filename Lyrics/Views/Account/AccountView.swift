import SwiftUI

/// The Account section: who's signed in, and logging out. It used to be a menu beside the
/// song on Now Playing, where the device button sits now.
struct AccountView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @State private var confirmsLogout = false

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @ScaledMetric(relativeTo: .title2) private var avatarSide: CGFloat = 72

    var body: some View {
        let summary = AccountSummary(name: coordinator.accountName)
        let inset = PlayerStyle.browseInset

        ScrollView {
            VStack(alignment: .leading, spacing: PlayerStyle.inset) {
                profileHeader(summary)
                accountActions
            }
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .padding(.top, 12)
            .padding(.bottom, PlayerStyle.inset + miniPlayerHeight)
        }
        .fadesAboveMiniPlayer()
        .browseSurface()
        .navigationTitle("Account")
        #if os(iOS)
        .toolbarTitleDisplayMode(isLarge ? .large : .inlineLarge)
        #endif
        .confirmationDialog("Log out of Spotify?", isPresented: $confirmsLogout, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) {
                AccountSummary.logOut(coordinator: coordinator, auth: auth)
            }
        }
    }

    private func profileHeader(_ summary: AccountSummary) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlayerStyle.artworkGap))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            LibraryArtwork(id: summary.title, symbol: "person.fill")
                .frame(width: avatarSide, height: avatarSide)
                .clipShape(.circle)
                .overlay {
                    Circle()
                        .stroke(.white.opacity(0.16), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(summary.title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(summary.subtitle)
                    .font(PlayerStyle.subtitle)
                    .foregroundStyle(PlayerStyle.secondaryText(contrast))
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var accountActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                Button(role: .destructive) {
                    confirmsLogout = true
                } label: {
                    Label {
                        Text("Log Out")
                            .foregroundStyle(.white)
                    } icon: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .foregroundStyle(.red)
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: PlayerStyle.largeCoverRadius))

            Text("Logging out stops following what Spotify plays here. Spotify keeps playing on your devices.")
                .font(.footnote)
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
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
