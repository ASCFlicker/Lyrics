#!/bin/bash
# Run from a logged-in macOS session with the window unobscured. Defaults to 80 and 400 rows.
# Compare REV=<baseline> Benchmarks/shimmer/run.sh with Benchmarks/shimmer/run.sh.
# Count bar evaluations in a temporary production source copy. CPU includes the whole process.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d /tmp/LyricsShimmer.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
source=Lyrics/Views/TranslationShimmer.swift
if [[ -n ${REV:-} ]]; then
    git show "$REV:$source" > "$scratch/source.swift"
    source="$scratch/source.swift"
fi
sed -e '/^#Preview/,$d' -e '/private func bar(size:.*{/a\
        Probe.tick(seed)
' "$source" > "$scratch/TranslationShimmer.swift"
swiftc -O Benchmarks/shimmer/Benchmark.swift "$scratch/TranslationShimmer.swift" -o "$scratch/benchmark"
if [[ $# == 0 ]]; then set -- 80 400; fi
for rows in "$@"; do
    "$scratch/benchmark" "$rows"
done
