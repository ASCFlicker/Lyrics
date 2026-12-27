import SwiftUI

/// The **Aa** menu: romanization and translation toggles, each labelled with its source, and
/// the translation model when there's a choice. Empty when there's nothing to offer (a
/// Latin-script song in the device language).
struct LyricsOptionsMenu: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    /// Translation models for this song's languages; `nil` when no line needs translation.
    let translationModels: [LyricsTranslation.Model]?
    @Binding var showRomanization: Bool
    @Binding var showTranslation: Bool
    @Binding var translationModel: LyricsTranslation.Model
    let style: LyricsToolStyle

    private var translationAvailability: LyricsTranslation.Availability {
        LyricsTranslation.availability(of: translationModels)
    }

    var body: some View {
        if !coordinator.romanizedLines.isEmpty || translationAvailability != .notNeeded {
            Menu {
                if !coordinator.romanizedLines.isEmpty {
                    Toggle(isOn: $showRomanization) {
                        Label(romanizationTitle, systemImage: "character.textbox")
                        Text(romanizationSourceText)
                    }
                }
                switch translationAvailability {
                case .available:
                    Toggle(isOn: $showTranslation) {
                        Label("Translation", systemImage: "translate")
                        Text(LyricsTranslation.targetLanguageName.map { "On device, into \($0)" } ?? "On device")
                    }
                    if let models = translationModels, models.count > 1 {
                        modelMenu(models)
                    }
                case .unavailable:
                    // Shown disabled so it's clear translation exists but can't run here.
                    Toggle(isOn: .constant(false)) {
                        Label("Translation", systemImage: "translate")
                        Text("Not available on this device")
                    }
                    .disabled(true)
                case .notNeeded:
                    EmptyView()
                }
            } label: {
                switch style {
                case .toolbar:
                    Label("Lyrics options", systemImage: "textformat")
                case .plain:
                    PlayerIcon(symbol: "textformat")
                case .glass:
                    Image(systemName: "textformat")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 24, minHeight: 24)
                }
            }
            .modifier(LyricsToolLook(style: style))
            // The Mac otherwise adds a chevron beside the circle.
            .menuIndicator(.hidden)
            .accessibilityLabel("Lyrics options")
        }
    }

    /// Toggles rather than a picker, since menu toggles show each model's description.
    private func modelMenu(_ models: [LyricsTranslation.Model]) -> some View {
        let active = models.contains(translationModel) ? translationModel : models[0]
        return Menu {
            ForEach(models) { model in
                Toggle(isOn: Binding(get: { model == active }, set: { if $0 { translationModel = model } })) {
                    Text(model.title)
                    Text(model.detail)
                }
            }
        } label: {
            Label("Translation Model", systemImage: "sparkles")
            Text(active.title)
        }
    }

    /// NetEase's romanization isn't always pinyin (Cantonese songs get Cantonese readings).
    private var romanizationTitle: String {
        coordinator.romanizationSource == .onDevice ? Romanizer.name(for: coordinator.lyricsLanguage) : "Romanization"
    }

    private var romanizationSourceText: String {
        switch coordinator.romanizationSource {
        case .onDevice: "On device"
        case .netEase(allLines: true): "From NetEase"
        case .netEase(allLines: false): "From NetEase, some lines on device"
        }
    }
}

/// Now Playing's glass circle around a header button, or a white symbol; nothing in a toolbar,
/// which has its own look.
private struct LyricsToolLook: ViewModifier {
    let style: LyricsToolStyle

    func body(content: Content) -> some View {
        switch style {
        case .glass:
            content
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
        case .plain:
            content
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
        case .toolbar:
            content
        }
    }
}
