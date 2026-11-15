import SwiftUI

/// The Spotify Connect device picker. Placeholder until feature 6 (Devices) replaces this
/// file's contents.
struct DevicePicker: View {
    var body: some View {
        EmptyStateView(title: "Devices", systemImage: "hifispeaker.2", message: "Coming soon.")
    }
}

/// The device button under Now Playing's controls and in the mini player. Feature 6 (Devices)
/// fills it in to open `DevicePicker`; until then it shows nothing and takes no space.
struct DeviceButton: View {
    var body: some View {
        EmptyView()
    }
}
