#!/bin/bash
# Run from any checkout containing the baseline: bash Benchmarks/lyric-rows/run.sh [baseline]
set -euo pipefail
cd "$(dirname "$0")/../.."
baseline="${1:-7a866dc}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git show "$baseline:Lyrics/Views/LyricsScrollView.swift" > "$work/Before.swift"
cp Lyrics/Views/LyricsScrollView.swift "$work/After.swift"
builds=()
for version in Before After; do
    swiftc -O -j 1 -whole-module-optimization -parse-as-library -swift-version 5 \
        -module-cache-path "$work/modules-$version" -target "$(uname -m)-apple-macos26.0" \
        "$work/$version.swift" Lyrics/Lyrics/LyricLine.swift Lyrics/Views/LinePull.swift \
        Lyrics/Views/Shared/EvenLines.swift Lyrics/Views/Shared/PlayerStyle.swift \
        Benchmarks/lyric-rows/Shim.swift Benchmarks/lyric-rows/Benchmark.swift -o "$work/$version" &
    builds+=($!)
done
for build in "${builds[@]}"; do wait "$build"; done
for _ in 1 2 3; do
    for version in Before After; do echo "$version"; "$work/$version"; done
done
