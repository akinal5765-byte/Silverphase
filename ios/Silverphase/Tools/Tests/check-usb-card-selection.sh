#!/bin/sh
set -eu

source_dir="$(CDPATH= cd -- "$(dirname -- "$0")/../../Sources" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Compile the real selection model outside iOS, without an ImageCaptureCore
# connection. The remainder of that source is the device adapter.
awk '/^struct MobileTetherCardSelection / { active=1 } /^@MainActor$/ { if (active) exit } active' \
    "$source_dir/MobileTetherReceiver.swift" >"$work/check.swift"
cat >>"$work/check.swift" <<'SWIFT'
var card = MobileTetherCardSelection()
let available = ["first", "second", "third"]

precondition(card.begin(availableIDs: available).isEmpty)
card.toggle("third")
card.toggle("first")
card.toggle("missing")
precondition(card.begin(availableIDs: available) == ["first", "third"])
precondition(card.isImporting && card.total == 2 && card.finished == 0)
card.toggle("second")
precondition(!card.selected.contains("second"))
precondition(card.begin(availableIDs: available).isEmpty)

card.record("first", imported: true)
precondition(card.isImporting && card.finished == 1 && card.succeeded == 1)
precondition(card.imported == ["first"] && !card.selected.contains("first"))
card.record("third", imported: false)
precondition(!card.isImporting && card.finished == 2 && card.succeeded == 1)
precondition(card.selected.contains("third"))

card.toggle("first")
precondition(!card.selected.contains("first"))
precondition(card.begin(availableIDs: available) == ["third"])
card.removed("third")
card.record("third", imported: true)
precondition(!card.isImporting && card.succeeded == 1)
precondition(!card.selected.contains("third") && !card.imported.contains("third"))
card.removed("first")
precondition(card.imported.isEmpty)

card = MobileTetherCardSelection()  // New card/session: reused handles are new.
precondition(card.begin(availableIDs: available).isEmpty)
card.toggle("first")
precondition(card.begin(availableIDs: available) == ["first"])
print("12 USB card selection checks passed")
SWIFT
swift "$work/check.swift"
