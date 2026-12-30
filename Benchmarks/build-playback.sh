#!/bin/bash
# Build a temporary copy. Keep the extra benchmark flags out of the app.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=${1:?pass a git revision and a fresh absolute output directory}
output=${2:?pass an absolute output directory}
mkdir "$output"
git archive "$revision" Lyrics Lyrics.xcodeproj | tar -x -C "$output"
# Use the same signed-out storage for both demos, including the original control.
cp Lyrics/Auth/SpotifyAuthService.swift "$output/Lyrics/Auth/"
cd "$output"
python3 - "${3:-}" <<'PY'
import sys
from pathlib import Path

def insert(file, target, addition):
    path = Path(file)
    source = path.read_text()
    assert source.count(target) == 1, file
    path.write_text(source.replace(target, addition))

# Optional third argument for testing cadence alone on the optimized revision.
if sys.argv[1]:
    fps = int(sys.argv[1])
    if fps not in (15, 30):
        raise ValueError("Use 15 or 30 fps")
    prefix = "static let frameInterval: TimeInterval = 1.0 / "
    insert("Lyrics/Views/Backdrop.swift", prefix + "15", prefix + str(fps))

insert("Lyrics/Views/NowPlayingView.swift", "if let wash = artwork.wash {", """
    if let wash = artwork.wash ?? (CommandLine.arguments.contains("-DemoWash")
        ? CoverWash(CoverInk(red: 0.09, green: 0.18, blue: 0.21)) : nil) {
""")
insert("Lyrics/Spotify/SpotifyPlayerService.swift", "let progress = self.interpolatedProgressMs", """
    let progress = self.interpolatedProgressMs
    if progress >= 6000 {
        let marker = MainWindow.isInSight ? "demo-visible" : "demo-hidden"
        FileHandle.standardError.write(Data((marker + "\\n").utf8))
    }
""")
PY
xcodebuild build -project Lyrics.xcodeproj -scheme Lyrics -configuration Release \
    -destination 'platform=macOS,arch=arm64' -jobs 3 ONLY_ACTIVE_ARCH=YES \
    CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
    PRODUCT_BUNDLE_IDENTIFIER=local.lyrics.runtimebench -derivedDataPath "$output/build"
