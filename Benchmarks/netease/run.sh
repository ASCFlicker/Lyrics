#!/bin/bash
# Run from repo root. Optionally pass a git revision to measure that service instead.
set -eu
tmp=$(mktemp -d /tmp/netease.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
service=Lyrics/Lyrics/NetEaseLyricsService.swift
if [[ $# -gt 0 ]]; then
    git show "$1:$service"
else
    cat "$service"
fi > "$tmp/Service.swift"
# Same file so that the benchmark can seed the private actor cache without I/O.
cat Benchmarks/netease/Benchmark.swift >> "$tmp/Service.swift"
swiftc -O -j 3 -parse-as-library -module-cache-path "$tmp/modules" \
    "$tmp/Service.swift" Lyrics/Lyrics/{LyricLine,LRCParser,LyricsCache,LyricsService,Romanizer}.swift \
    Lyrics/App/Sessions.swift Lyrics/Spotify/{Models,Models+Catalog,Error+Cancellation}.swift -o "$tmp/bench"
"$tmp/bench"
