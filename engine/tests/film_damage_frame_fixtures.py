"""Derive damage input fixtures from the app's real format tables.

From repo root:
  python3 engine/tests/film_damage_frame_fixtures.py | /tmp/film-damage-frame -
The C++ test checks resolution/rotation separately. This script checks table
parity and exercises effective dimensions, not Swift editor runtime behavior.
"""
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]
desktop = root / "modern_UI/Spektrafilm/Spektrafilm/Model"
ios = root / "ios/Silverphase"
swift = (desktop / "Params.swift").read_text()
presets = {name: (float(short), float(long)) for name, short, long in re.findall(
    r'(?:FilmFrame\(|\.init\()id: "([^"]+)", short: ([\d.]+), long: ([\d.]+), isCine:', swift)}
mobile = json.loads((ios / "Resources/DesktopControlDefaults.json").read_text())["ui"]["frames"]
phone = {x["id"]: (x["short"], x["long"]) for x in mobile}
assert len(presets) == 10 and presets == phone, (presets, phone)

edge = (desktop / "FilmEdge.swift").read_text()
raw = dict(re.findall(r'case (\w+) = "([\w]+)"', edge.split("var id: String")[0]))
table = edge.split("var gateMM")[1].split("/// The film")[0]
edge_mac = {raw[name]: (float(w), float(h)) for name,w,h in re.findall(
    r'case \.(\w+):\s*\(([\d.]+), ([\d.]+)\)', table)}
table = (ios / "Sources/GalleryPreviewSizing.swift").read_text().split("static func aspect")[0]
edge_ios = {name: (float(w), float(h)) for name,w,h in re.findall(
    r'case "([\w]+)":\s*\(([\d.]+), ([\d.]+)\)', table)}
edge_default = re.search(r'default:\s*\(([\d.]+), ([\d.]+)\)',table)
assert edge_default is not None
edge_ios["135"] = tuple(map(float,edge_default.groups()))
assert len(edge_mac) == 10 and edge_mac == edge_ios, (edge_mac, edge_ios)

def dimensions(mm, aspect):
    print("f", mm, aspect, mm if aspect >= 1 else mm*aspect,
          mm/aspect if aspect >= 1 else mm)

def resolved(mm):
    return min(200, max(4,mm))  # effective long-edge bound, not editable UI range

for short, long in presets.values():
    for aspect in (1, 1.5, 2/3, 3, 1/3, 6):
        dimensions(resolved(short*max(aspect,1/aspect)),aspect)
        dimensions(resolved(long),aspect)
for w,h in edge_mac.values():
    print("g",w,h,w,h)
    print("g",h,w,h,w)
# Equivalent units, legacy wire-only long edge, and the extreme effective sizes.
for mm,aspect in ((24*1.5,1.5),(2.4*10*1.5,1.5),((24/25.4)*25.4*1.5,1.5),
                  (44,2.15),(resolved(80*3),3),(4,6),(4,1/6)):
    dimensions(mm,aspect)
