#!/bin/bash
# Run from repo root. Optionally pass a git revision to measure that LyricsService.swift instead.
set -eu
tmp=$(mktemp -d /tmp/provider-choice.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
service=Lyrics/Lyrics/LyricsService.swift
if [[ $# -gt 0 ]]; then
    git show "$1:$service" > "$tmp/LyricsService.swift"
else
    cp "$service" "$tmp/LyricsService.swift"
fi
swiftc -O -j 2 -parse-as-library -module-cache-path "$tmp/modules" \
    "$tmp/LyricsService.swift" \
    Lyrics/Lyrics/{LyricLine,LRCParser,LyricsCache,NetEaseLyricsService,Romanizer}.swift \
    Lyrics/App/Sessions.swift Lyrics/Spotify/{Models,Models+Catalog,Error+Cancellation}.swift \
    Benchmarks/provider-choice/Benchmark.swift \
    -o "$tmp/bench"
"$tmp/bench"
