import SwiftUI
import WidgetKit

/// Lock Screen launcher: tapping any of these opens Lyrics.
@main
struct LyricsWidgetBundle: WidgetBundle {
    var body: some Widget {
        LyricsLauncherWidget()
    }
}

struct LyricsLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LyricsLauncher", provider: LauncherProvider()) { _ in
            LauncherView()
        }
        .configurationDisplayName("Lyrics")
        .description("Open synced lyrics for what's playing on Spotify.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

/// The widget never changes, so one entry that never refreshes is enough.
struct LauncherProvider: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
    }

    func placeholder(in context: Context) -> Entry {
        Entry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

private struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) { Color.clear }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "quote.bubble.fill")
                    .font(.title2.weight(.semibold))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Lyrics")
                        .font(.headline)
                        .widgetAccentable()
                    Text("Synced lyrics")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Label("Lyrics", systemImage: "quote.bubble.fill")
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "quote.bubble.fill")
                    .font(.title2.weight(.semibold))
                    .widgetAccentable()
            }
        }
    }
}
