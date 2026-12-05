#!/bin/bash
# Capture the lab window and export its real files without touching the source.
set -euo pipefail
if [[ $# -lt 3 || $# -gt 4 ]]; then
    echo "usage: $0 LAB.app INPUT_IMAGE NEW_PROOF_DIRECTORY [--cleanliness]" >&2; exit 2
fi
case "${4:-}" in
    "") flag=--film-damage-proof-density; mode=legacy ;;
    --cleanliness) flag=--film-damage-proof-cleanliness; mode=cleanliness ;;
    *) echo "Unknown proof mode: $4" >&2; exit 2 ;;
esac
app="$1"
input="$2"
out="$3"
if [[ -e "$out" ]]; then echo "Choose a new proof directory." >&2; exit 2; fi
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
test "$id" = com.silverphase.editor.film-damage-atlasqa
test -f "$app/Contents/Resources/FilmDamageV06/atlas.u8"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
for trial in 0 1 2; do
    dest="$out/$trial"
    mkdir -p "$dest"
    copy="$dest/$(basename "$input")"
    ditto "$input" "$copy"
    /usr/bin/open -n -g -W --stdout "$dest/stdout.log" --stderr "$dest/stderr.log" "$app" --args \
        --snapshot 1152x864 "$dest/canvas.png" --open "$copy" --wait 18 \
        --film-damage-proof-folder "$dest/export" --film-damage-proof-format 135 \
        --film-damage-proof-stock kodak_portra_400 --film-damage-proof-size 1920 \
        --film-damage-proof-seed 125 "$flag" "$trial"
    grep -q FILM_DAMAGE_PROOF_OK "$dest/stdout.log"
    test -s "$dest/canvas.png" && test -s "$dest/export/replay.png"
done
"${PYTHON:-python3}" - "$out" "$mode" <<'PY'
from pathlib import Path
import sys
import numpy as np
from PIL import Image

p = Path(sys.argv[1])
def read(trial, file):
    with Image.open(p / str(trial) / "export" / (file + ".png")) as im:
        return np.asarray(im.convert("RGB"), dtype=np.int16)

off = read(0, "off")
scratch = read(0, "scratches")
counts = []
for trial in range(3):
    assert np.array_equal(off, read(trial, "off")), "density changed bypass"
    assert np.array_equal(scratch, read(trial, "scratches")), "density changed scratches"
    assert np.array_equal(read(trial, "both"), read(trial, "replay")), "seed did not replay"
    delta = np.max(abs(read(trial, "dust") - off), axis=2)
    counts.append(int(np.count_nonzero(delta > 4)))
if sys.argv[2] == "cleanliness":
    assert 0 < counts[0] < counts[1] < counts[2], f"cleanliness contrast not visible: {counts}"
    print(f"PASS: thresholded native dust/fibre pixels (clean, standard, more traces): {counts}")
else:
    assert counts[0] > counts[2] > counts[1] > 0, f"distinct density trial not visible: {counts}"
    print(f"PASS: thresholded native dust pixels (reference, sparse, moderate): {counts}")
PY
