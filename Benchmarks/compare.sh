#!/bin/bash
# Run the core comparisons sequentially on a Mac with Xcode installed.
set -euo pipefail
cd "$(dirname "$0")/.."
baseline=c5d8621
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export SWIFT_DETERMINISTIC_HASHING=1

git archive "$baseline" Lyrics/Lyrics | tar -x -C "$work"
for version in baseline current; do
    echo "== $version =="
    if [[ $version == baseline ]]; then
        sourceDir="$work/Lyrics/Lyrics"
        flags=(-D BASELINE)
        bash Benchmarks/netease/run.sh "$baseline"
    else
        sourceDir=Lyrics/Lyrics
        flags=(-D CURRENT)
        bash Benchmarks/netease/run.sh
    fi
    swiftc -O -whole-module-optimization "${flags[@]}" \
        "$sourceDir"/{LyricLine,LRCParser,Romanizer}.swift Benchmarks/prefetch/Benchmark.swift -o "$work/reading"
    "$work/reading"
    swiftc -O -whole-module-optimization "$sourceDir"/{LyricLine,LRCParser}.swift \
        Benchmarks/lrc-parser/main.swift -o "$work/parser"
    "$work/parser"
    swiftc -O "$sourceDir"/{LyricLine,LRCParser,LyricsCache}.swift Benchmarks/prune/Prune.swift -o "$work/prune"
    "$work/prune"
done

swiftc -O -whole-module-optimization Lyrics/Lyrics/LyricLine.swift Lyrics/Views/LyricsTranslation.swift \
    Benchmarks/translation/main.swift -o "$work/stream"
"$work/stream"
bash Benchmarks/sung-lines/run.sh
