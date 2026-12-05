#!/usr/bin/env python3
"""Pack the local v0.6 generated-mask archive into the experimental Mac atlas."""
import argparse
import hashlib
from io import BytesIO
import json
from pathlib import Path
import zipfile

import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt, maximum_filter

def mask_round_core(a: np.ndarray) -> float:
    """Compactness of the bright core, independent of padded mask size."""
    yy, xx = np.where(a >= a.max() * .55)
    if len(xx) < 4:
        return 0.0
    lo, hi = np.linalg.eigvalsh(np.cov(np.stack((xx, yy)), bias=True))
    fill = len(xx) / ((np.ptp(xx) + 1) * (np.ptp(yy) + 1))
    return float(np.sqrt(max(0.0, lo) / max(1e-9, hi)) * min(1, fill / .76))


def track_response(a: np.ndarray) -> dict:
    """Robust core peaks along a horizontal track, excluding the ends."""
    ridge = a.max(axis=0)
    active = np.flatnonzero(ridge >= max(.10, .18 * ridge.max()))
    if len(active) < 3:
        return {}
    ridge = ridge[active[0]:active[-1]+1]
    trim = len(ridge) // 12
    inner = ridge[trim:len(ridge)-trim]
    mid, high = np.percentile(inner, [50, 90])
    return dict(trackCoreMedian=float(mid), trackCoreP90=float(high))


def pack(source: Path, out: Path) -> None:
    source_root = "Silverphase-Film-Damage-Library-v0.6/"
    accepted = {"dust": 168, "hair-fiber": 125, "scratch": 81}
    with zipfile.ZipFile(source) as archive:
        items = json.loads(archive.read(source_root + "manifest.json"))["assets"]
        if len(items) != 374 or len({item["id"] for item in items}) != len(items):
            raise ValueError("Expected the v0.6 library with 374 unique masks")
        masks = []
        for category, expected in accepted.items():
            if sum(item["category"] == category for item in items) != expected:
                raise ValueError("Unexpected library inventory: " + category)
        for item in items:
            raw = archive.read(source_root + item["file"])
            if hashlib.sha256(raw).hexdigest() != item["sha256"]:
                raise ValueError("Mask SHA-256 failed: " + item["id"])
            mask = Image.open(BytesIO(raw))
            if mask.mode != "L" or any(d <= 0 or d > 2040 for d in mask.size):
                raise ValueError("Invalid grayscale mask: " + item["id"])
            if item["source_axis"] == "y":
                mask = mask.transpose(Image.Transpose.ROTATE_90)
            masks.append((mask.copy(), item))
    masks.sort(key=lambda x: (-x[0].height, x[1]["id"]))
    width, x, y, row = 2048, 4, 4, 0
    layout = []
    for mask, item in masks:
        if x + mask.width + 4 > width:
            y, x, row = y + row + 8, 4, 0
        layout.append((x, y, mask, item))
        x, row = x + mask.width + 8, max(row, mask.height)
    height = y + row + 4
    if height > 8192:
        raise ValueError("Atlas dimensions exceed the lab texture limit")
    atlas = Image.new("L", (width, height))
    catalog = []
    for x, y, mask, item in layout:
        a = np.asarray(mask, dtype=float) / 255
        peak = a.max()
        if peak <= 0:
            raise ValueError("Empty mask: " + item["id"])
        atlas.paste(mask, (x, y))
        entry = dict(id=item["id"], category=item["category"],
                     pixels=[x, y, mask.width, mask.height],
                     visible=max(item["visible_px"]), core=item["measured_line_core_px"] or 0)
        if entry["category"] == "dust":
            entry["coverageP90"] = float(np.quantile(a[a > peak * .25], .9))
            entry["roundCore"] = mask_round_core(a)
        if entry["category"] == "hair-fiber":
            d = distance_transform_edt(a > peak * .5)
            ridges = d[(d == maximum_filter(d, 3)) & (d > 0)]
            entry["opticalCorePixels"] = float(2 * np.median(ridges))
        if entry["category"] == "scratch":
            entry.update(track_response(a))
        catalog.append(entry)
    out.mkdir(parents=True, exist_ok=True)
    (out / "atlas.u8").write_bytes(atlas.tobytes())
    (out / "atlas.json").write_text(json.dumps(
        dict(width=width, height=height, stamps=sorted(catalog, key=lambda x: x["id"])),
        indent=2) + "\n")
    print(f"Packed {len(catalog)} local masks into {width}×{height}: {out}")

if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("archive", type=Path)
    args.add_argument("output", type=Path)
    opt = args.parse_args()
    pack(opt.archive, opt.output)
