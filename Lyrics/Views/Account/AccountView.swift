import SwiftUI

/// Account: who's signed in, and logging out. A section on iPad and Mac, and a sheet on iPhone.
struct AccountView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    /// Closes the sheet; nil for the section.
    var onDone: (() -> Void)? = nil
    @State private var confirmsLogout = false
    /// What's on it, for a sheet no taller than that.
    @State private var height: CGFloat = 230

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.browseInset) private var inset
    @ScaledMetric(relativeTo: .title2) private var avatarSide: CGFloat = 72

    var body: some View {
        let summary = AccountSummary(name: coordinator.accountName)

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
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        }
        .fadesAboveMiniPlayer()
        .browseSurface()
        .navigationTitle("Account")
        // Under its bar.
        .presentationDetents([.height(height + 64), .large])
        #if os(iOS)
        .toolbarTitleDisplayMode(onDone != nil ? .inline : isLarge ? .large : .inlineLarge)
        #endif
        .toolbar {
            if let onDone {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
            }
        }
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
                    .foregroundStyle(.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(summary.subtitle)
                    .font(PlayerStyle.subtitle)
                    .foregroundStyle(.paleInk)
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
                            .foregroundStyle(.ink)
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
            .glassEffect(.regular, in: .rect(cornerRadius: PlayerStyle.boxRadius + 4))

            Text("Logging out disconnects this app from Spotify. Music keeps playing on your devices.")
                .font(.footnote)
                .foregroundStyle(.paleInk)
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
