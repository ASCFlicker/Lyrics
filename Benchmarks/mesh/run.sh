#!/bin/bash
# Renders the production mesh offscreen and reports how far it moves between frames. Opens no window.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -f "$dir/main.swift" "$dir/mesh"; rmdir "$dir"' EXIT
{
    echo 'import SwiftUI'
    echo 'import AppKit'
    sed -n '/^struct MeshBackdrop:/,/^}/p' Lyrics/Views/Backdrop.swift
    cat Benchmarks/mesh/main.swift
} > "$dir/main.swift"
swiftc -O -j 2 "$dir/main.swift" Lyrics/Views/MeshDrift.swift Lyrics/App/MainWindow.swift -o "$dir/mesh"
"$dir/mesh"
