#!/bin/bash
# From the repository root, run with bash. Pass c5d8621e to measure the original SearchView path.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
flags=(-O -whole-module-optimization)
if [[ $# == 1 ]]; then
    flags+=(-DBASELINE)
    git show "$1:Lyrics/Lyrics/KeptLines.swift" > "$tmp/KeptLines.swift"
    {
        echo 'import Foundation'
        git show "$1:Lyrics/Views/KeptLineViews.swift" | sed -n '/^enum TodaysLine {/,/^}/p'
        git show "$1:Lyrics/Views/Browse/SearchView.swift" | sed -n '/^private struct FoundLine: /,/^}/p' | sed 's/^private //'
    } > "$tmp/Original.swift"
else
    cp Lyrics/Lyrics/KeptLines.swift "$tmp/"
fi
# Only the color types are needed from the view layer.
{
    sed '/^struct WashView:/,$d' Lyrics/Views/Shared/CoverInk.swift
    sed -n '/^enum ArtworkBrightness {/,/^}/p' Lyrics/Views/NowPlayingArtwork.swift
} > "$tmp/Colors.swift"
swiftc "${flags[@]}" Lyrics/Spotify/Models{,+Catalog}.swift Lyrics/Lyrics/LyricLine.swift \
    "$tmp"/*.swift Benchmarks/kept-lines/Benchmark.swift -o "$tmp/bench"
"$tmp/bench"
