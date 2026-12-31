#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d /tmp/LyricsPiPBenchmark.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
# Only this value type from PlaybackCoordinator is needed for frame construction.
{ echo 'import Foundation'; sed -n '/^struct InstrumentalBreak:/,/^}/p' Lyrics/Playback/PlaybackCoordinator.swift; } > "$work/Break.swift"
swiftc -O -whole-module-optimization -module-cache-path "$work/cache" \
    Lyrics/Spotify/Models{,+Catalog}.swift Lyrics/Lyrics/LyricLine.swift "$work/Break.swift" \
    Lyrics/PictureInPicture/LyricsPiPFrame.swift Benchmarks/pip-visibility/main.swift -o "$work/benchmark"
"$work/benchmark"
