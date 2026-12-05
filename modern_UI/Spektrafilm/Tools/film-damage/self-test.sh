#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$(cd "$here/../../Spektrafilm" && pwd)"
if [[ $# != 1 ]]; then echo "usage: $0 PACKED_ATLAS_JSON" >&2; exit 2; fi
work="$(mktemp -d "${TMPDIR:-/tmp}/sp-damage-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
# Extract the app's film-gate table, not a second copy that can drift.
sed -n '/^struct FilmFrame:/,/^\/\/\/ The unit/{ /^\/\/\/ The unit/!p; }' "$app/Model/Params.swift" > "$work/FilmFrame.swift"
xcrun swiftc -O -D SILVERPHASE_FILM_DAMAGE_LAB "$app/Canvas/FilmDamage.swift" \
    "$work/FilmFrame.swift" "$here/tests/main.swift" -o "$work/lab-test"
"$work/lab-test" "$1"
