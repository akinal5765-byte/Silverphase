#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun --sdk macosx swiftc -D DEBUG "$here/Sources/OutsideFrameGeometry.swift" "$here/Tests/OutsideFrameGeometryChecks.swift" -o "$scratch/check"
"$scratch/check"
