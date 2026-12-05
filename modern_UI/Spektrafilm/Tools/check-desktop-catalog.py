#!/usr/bin/env python3
"""Verify every desktop UI and OS catalog; run with --refresh to regenerate the source manifest."""
import argparse
import collections
import json
from pathlib import Path
import plistlib
import re
import subprocess

tools = Path(__file__).resolve().parent
app = tools.parent / "Spektrafilm"
copy = app / "Resources/DesktopCopy"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--refresh", action="store_true")
parser.add_argument("--inventory", type=Path, help="precomputed export-desktop-copy.sh output")
options = parser.parse_args()

def unique(pairs):
    result = {}
    for k, v in pairs:
        if k in result: raise ValueError(f"duplicate key: {k}")
        result[k] = v
    return result

def read(path):
    return json.loads(path.read_text(), object_pairs_hook=unique)

inventory = (read(options.inventory) if options.inventory else
             json.loads(subprocess.check_output([tools / "export-desktop-copy.sh"])))
if not inventory: raise SystemExit("No desktop copy found.")
if options.refresh:
    (copy / "source.json").write_text(json.dumps(inventory, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
if inventory != read(copy / "source.json"):
    raise SystemExit("Desktop source manifest is stale. Run check-desktop-catalog.py --refresh and translate changed copy.")

locales = ["ja", "ko", "de", "fr", "es"]
def protected(text):
    # Swift interpolations and named filename-template tokens, plus printf directives.
    slots = collections.Counter(re.findall(r"\{(?:[1-9]\d*|[A-Za-z][A-Za-z0-9]*)\}", text))
    fmt = re.findall(r"%(?:\d+\$)?[-#+0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:ll|hh|l|h|z|t|j)?[aAeEfFgGdiuoxXcsp@%]", text)
    return slots, fmt

for locale in locales:
    table = read(copy / (locale + ".json"))
    missing = set(inventory) - set(table)
    if missing: raise SystemExit(f"{locale}: missing {len(missing)} keys: " + repr(sorted(missing)[:5]))
    for key, value in table.items():
        mantissa, separator, index = key.rpartition("|one:")
        source_key = mantissa if separator else key
        original = inventory.get(source_key)
        if original is None or (separator and "{" + index + "}" not in original):
            raise SystemExit(f"{locale}: unknown key/variant {key!r}")
        if not isinstance(value, str) or not value.strip() or protected(value) != protected(original):
            raise SystemExit(f"{locale}: empty or mismatched arguments for {key!r}: {value!r}")
    print(f"{locale}: {len(inventory)} desktop strings + {len(table)-len(inventory)} singular forms")

plist = plistlib.loads((app / "Info.plist").read_bytes())
native = read(app / "Localization/InfoPlist.xcstrings")
keys = {k: v for k, v in plist.items() if k.endswith("UsageDescription") or k == "NSHumanReadableCopyright"}
keys.update({t["UTTypeDescription"]: t["UTTypeDescription"] for t in plist.get("UTExportedTypeDeclarations", [])})
if set(keys) != set(native["strings"]): raise SystemExit("InfoPlist.xcstrings keys differ from Info.plist")
for key, value in keys.items():
    localized = native["strings"][key]["localizations"]
    for locale in ["en", "zh-Hans", "zh-Hant"] + locales:
        unit = localized[locale]["stringUnit"]
        if unit["state"] != "translated" or not unit["value"].strip():
            raise SystemExit(f"{locale}: incomplete system copy {key}")
    if value != localized["en"]["stringUnit"]["value"]:
        raise SystemExit(f"{key}: English fallback and catalog differ")
print(f"System copy: {len(keys)} entries × 8 locales")
