#!/bin/bash
# Build isolated, signed-out copies for foreground iPhone simulator measurements.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=${1:?pass a revision, absolute output path and short identifier}
output=${2:?pass an absolute output directory}
name=${3:?pass a short alphanumeric label}
[[ "$output" = /* && "$name" =~ ^[a-zA-Z0-9]+$ ]]
mkdir "$output"
git archive "$revision" Lyrics LyricsWidget Lyrics.xcodeproj | tar -x -C "$output"
cp Lyrics/Auth/SpotifyAuthService.swift "$output/Lyrics/Auth/"
cp Lyrics/App/Sessions.swift "$output/Lyrics/App/"
cd "$output"
sed -i '' "s/PRODUCT_BUNDLE_IDENTIFIER = lyrics.app/PRODUCT_BUNDLE_IDENTIFIER = local.lyrics.playback.$name/g" Lyrics.xcodeproj/project.pbxproj
grep -q "PRODUCT_BUNDLE_IDENTIFIER = local.lyrics.playback.$name;" Lyrics.xcodeproj/project.pbxproj
python3 - <<'PY'
from pathlib import Path

def insert(file, target, addition):
    path = Path("Lyrics") / file
    source = path.read_text()
    assert source.count(target) == 1, target
    path.write_text(source.replace(target, addition))

demo = 'App/DemoSong.swift'
insert(demo, 'ProcessInfo.processInfo.arguments.contains("-DemoSong")', 'true')
with (Path('Lyrics') / demo).open('a') as out:
    out.write(r"""
import UIKit
@MainActor enum PlaybackProbe {
    static var shell = 0, scroll = 0, row = 0, flight = 0
    static var active = true
    static var start = (cpu: UInt64(0), wall: 0.0, line: 0)
    static var finished = false
    static let file = URL.documentsDirectory.appendingPathComponent("playback.log")
    static func tick(_ ms: Int, _ line: Int) {
        guard !finished, ms >= 8000 else { return }
        active = active && UIApplication.shared.applicationState == .active
        let now = Date.timeIntervalSinceReferenceDate
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        if start.cpu == 0 {
            start = (cpu, now, line)
            shell = 0; scroll = 0; row = 0; flight = 0
        } else if ms >= 29000 {
            finished = true
            let seconds = now - start.wall
            let percent = Double(cpu - start.cpu) / 1e7 / seconds
            let log = "active=\(active) seconds=\(seconds) cpu_percent=\(percent) lines=\(line - start.line) shell=\(shell) scroll=\(scroll) row=\(row) flight=\(flight)\n"
            try! log.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
""")
insert('Playback/PlaybackCoordinator.swift','private func tick() {',
       'private func tick() {\n        defer { PlaybackProbe.tick(clock.progressMs, current.lowerBound) }')
def count(file, anchor, name):
    insert(file, anchor, f'let _ = PlaybackProbe.{name} += 1\n        ' + anchor)
count('Views/Shell/AppShell.swift','let isPlayerUp = navigation.isNowPlayingExpanded','shell')
count('Views/LyricsScrollView.swift','let verseStarts = Self.verseStarts(in: lines), verseGap:', 'scroll')
# The start of a row's body, which has moved since the first revisions.
rows = Path('Lyrics/Views/LyricsScrollView.swift').read_text()
starts = ['let color = isKept && contrast != .increased ?', 'words(opacity: isPulled ? 1 : max(look.opacity, 0.002))']
count('Views/LyricsScrollView.swift', next(s for s in starts if s in rows), 'row')
count('Views/Shell/CoverFlight.swift','if copy != nil {', 'flight')
PY
xcodebuild build -project Lyrics.xcodeproj -scheme Lyrics -configuration Release \
    -destination 'generic/platform=iOS Simulator' -jobs 3 ARCHS=arm64 \
    CODE_SIGNING_ALLOWED=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
    -derivedDataPath "$output/build"
