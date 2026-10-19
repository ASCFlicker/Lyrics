# Lyrics — Spotify

iOS companion app that signs into Spotify, reads the currently playing track, and shows synced lyrics line by line over the blurred album art. Works in portrait and landscape.

- **Playback control:** play/pause, previous/next, drag or tap the progress bar to seek, and tap a lyric line to jump to it.
- **Romanization:** pinyin (Chinese), romaji (Japanese), Revised Romanization (Korean), BGN (Russian/Ukrainian), and ASCII transliteration for other scripts, all on device. Toggle it from the **Aa** menu.
- **Translation:** on-device translation into your iPhone's language with Apple's Translation framework, toggled from the same menu. iOS may ask once to download the language pair. The Simulator can't translate, so test this on a device.

Spotify does not expose lyrics through its public API, so synced lines are loaded from [LRCLIB](https://lrclib.net).

## Requirements

- Xcode 26+ / iOS 26+
- A free [Spotify Developer](https://developer.spotify.com/dashboard) app
- Spotify Premium is **not** required to see lyrics. It **is** required for playback control, because Spotify only allows Premium accounts to control playback through its Web API.

## Spotify setup

1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and create an app.
2. Under **Settings → Redirect URIs**, add exactly:

   ```text
   lyrics://spotify-callback
   ```

3. Under **Settings → User Management**, add the name and email of every Spotify account that will sign in, including your own. While the app is in Development Mode, any account not on this list gets `403: The user is not registered for this application` and the app shows nothing playing.
4. Copy the **Client ID**.
5. Paste it into [`Lyrics/Resources/Config.plist`](Lyrics/Resources/Config.plist):

   ```xml
   <key>SpotifyClientID</key>
   <string>YOUR_REAL_CLIENT_ID</string>
   ```

## Open & run

1. Open `Lyrics.xcodeproj` in Xcode.
2. Select the **Lyrics** target → **Signing & Capabilities** → choose your Team.
3. Run on an iPhone Simulator or device.
4. Tap **Connect with Spotify**, authorize, then play any track in the Spotify app (or another Spotify device on the same account).
5. If you signed in before playback control existed, tap **Enable playback controls** and approve the new permission.

## How it works

| Piece | Role |
| --- | --- |
| `SpotifyAuthService` | Authorization Code + PKCE via `ASWebAuthenticationSession`; tokens in Keychain |
| `SpotifyPlayerService` | Polls `/v1/me/player/currently-playing` about once per second |
| `LyricsService` | Fetches synced LRC from LRCLIB (`/api/get`, falling back to `/api/search`, which stays up when `/api/get` is overloaded) |
| `PlaybackCoordinator` | Maps interpolated progress → current lyric line; retries lyrics on server errors; forwards playback commands |
| `Romanizer` | Detects the lyrics language and romanizes non-Latin lines |
| `LyricsTranslationModifier` | Translates lines with Apple's Translation framework |
| `NowPlayingView` | Portrait and landscape layouts over `ArtworkBackdrop` (Liquid Glass controls, iOS 26) |

## Privacy / scopes

Requested Spotify scopes:

- `user-read-currently-playing`
- `user-read-playback-state`
- `user-modify-playback-state` (play, pause, skip, seek)

The app only changes playback when you tap a control. Lyrics come from LRCLIB, and romanization and translation run on device.
