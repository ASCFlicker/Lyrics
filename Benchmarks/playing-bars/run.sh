#!/bin/bash
# Headless comparison of Baseline (GeometryReader/ForEach/Capsule), SwiftUI Canvas,
# and production PlayingBarsLayerController (Core Animation). Creates no GUI window.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d /tmp/LyricsPlayingBars.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
{
    printf 'import AppKit\nimport Foundation\nimport QuartzCore\n'
    sed -n '/^enum PlayingBarsModel {/,/^#if os(iOS)/p' Lyrics/Views/Shared/SongSelection.swift | sed '$d'
} > "$scratch/Production.swift"
swiftc -O -parse-as-library -module-cache-path "$scratch/modules" \
    "$scratch/Production.swift" Benchmarks/playing-bars/Benchmark.swift \
    -o "$scratch/benchmark"
"$scratch/benchmark"
