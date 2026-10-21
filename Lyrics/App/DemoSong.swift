#if DEBUG
import Foundation

/// A made-up song for trying the app without Spotify. Launch a Debug build with `-DemoSong`
/// (ticked under Edit Scheme → Run → Arguments). Playback runs on a local clock and the lyrics
/// are built in, so nothing goes to Spotify, LRCLIB, or NetEase, which keeps repeated test
/// launches from tripping Spotify's rate limit. Signing in isn't needed.
enum DemoSong {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-DemoSong")

    /// Like Spotify, the demo stops reporting the song once it has been paused this long.
    static let dropsPausedAfter: TimeInterval = 10
    /// The app keeps the paused demo song up this long instead of 5 minutes, so the whole
    /// hold can be watched: paused lyrics stay after the drop, then "Nothing playing" shows.
    static let pausedHold: TimeInterval = 30
    /// Once "Nothing playing" has shown this long, the demo starts the song again from the
    /// beginning, so the whole cycle can be watched again without relaunching.
    static let restartsAfter: TimeInterval = 10

    static let track = Track(
        id: "DemoSong0000000000000",
        name: "Demo Song",
        durationMs: introMs + text.count * lineSpacingMs + breakMs + 6_000,
        artists: [Artist(name: "Lyrics Demo")],
        album: Album(name: "Demo", images: [])
    )

    /// One line every few seconds, with a mix of short and long lines to show wrapping. A long
    /// intro and an instrumental break midway show the dots, and the last line ends before the
    /// song does, so the outro, with no line being sung, shows too.
    static let lines: [LyricLine] = text.enumerated().map { index, line in
        let startMs = introMs + index * lineSpacingMs + (index >= breakBeforeLine ? breakMs : 0)
        let time = Double(startMs) / 1000
        // The line before the break and the last line end early, leaving the break and the outro.
        let endsEarly = index == breakBeforeLine - 1 || index == text.count - 1
        return LyricLine(id: index, time: time, text: line, endTime: endsEarly ? time + 3 : nil)
    }

    private static let lineSpacingMs = 3_500
    /// Long enough for dots before the first line.
    private static let introMs = 6_000
    /// The instrumental break comes before this line.
    private static let breakBeforeLine = 26
    private static let breakMs = 10_000

    private static let text = [
        "Streetlights hum a quiet tune",
        "Painted shadows on the avenue",
        "I left the window open wide",
        "So the city could come inside",
        "Every rooftop holds a secret of its own, and I've been listening all night long",
        "Turn it up",
        "Let the morning wait for us",
        "We don't need a map tonight",
        "Just the radio and the neon light",
        "Hold on, hold on",
        "The record keeps on spinning round",
        "Hold on, hold on",
        "We're never coming down",
        "Paper planes above the bay",
        "Carry all the words I couldn't say",
        "Coffee cups and borrowed time",
        "Your laugh still echoing in mine",
        "If the stars forget our names, we'll write them in the sky with chalk and gasoline",
        "Turn it up",
        "Let the morning wait for us",
        "We don't need a map tonight",
        "Just the radio and the neon light",
        "Hold on, hold on",
        "The record keeps on spinning round",
        "Hold on, hold on",
        "We're never coming down",
        "Slow it down",
        "Feel the floor beneath our feet",
        "Every heartbeat keeps the beat",
        "Turn it up",
        "Let the morning wait for us",
        "Hold on, hold on",
        "We're never coming down"
    ]
}
#endif
