#!/bin/bash
# From the repo root: Benchmarks/floating/run.sh [git-revision]
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/lyrics-floating.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
sourceFile=Lyrics/PictureInPicture/LyricsPiPTranslations.swift
{
    if [ "$#" -gt 0 ]; then git show "$1:$sourceFile"; else cat "$sourceFile"; fi
    # Same-file extension to supply saved results without running the translation service.
    cat Benchmarks/floating/Benchmark.swift
} > "$tmp/LyricsPiPTranslations.swift"
xcrun swiftc -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$tmp/modules}" -O -whole-module-optimization -parse-as-library \
    Lyrics/Lyrics/LyricLine.swift Lyrics/Views/LyricsTranslation.swift \
    "$tmp/LyricsPiPTranslations.swift" -o "$tmp/bench"
SWIFT_DETERMINISTIC_HASHING=1 "$tmp/bench" -showTranslation YES -translationModel fast
