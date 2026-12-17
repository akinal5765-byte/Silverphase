"""Bound preview scratch and compare complete RGBA16 outputs on Metal.

    engine/build.sh dylib
    python3 engine/tests/preview_memory.py
    python3 engine/tests/preview_memory.py --before /path/to/old/engine/build/libspektrafilm_engine.dylib --large

Build the reference from the same digital-scan baseline. Each dylib loads
its own sibling resources/ (including the matching metallib). --large also
runs a separate 60 MP preview. The counters are GPU pool bytes, not app RSS.
"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path

import numpy as np

from spk_ctypes import Engine


def source(w: int, h: int) -> np.ndarray:
    # High-frequency content through every band boundary, distinct mirrored
    # edges and highlights above 1. Fill in place even for the 60 MP probe.
    image = np.empty((h, w, 3), np.float32)
    rng = np.random.default_rng(345)
    for y in range(0, h, 128):
        stripe = image[y:y + 128]
        rng.random(dtype=np.float32, out=stripe)
        stripe *= stripe
    image[:, 0, :] = [0, 1, 5]
    image[-1, :, :] = [3, 0, 1]
    return image


def probe(dylib: Path, image: np.ndarray, edge: int, tier: str, scan: bool):
    params = dict(product_defaults=True, film_stock="kodak_portra_400",
                  print_stock="kodak_supra_endura", digital_scan=scan, film_strength=100,
                  auto_exposure=True, preview_long_edge=edge, grain_active=True,
                  halation_active=True, glare_active=True, input_color_space="ProPhoto RGB",
                  input_cctf_decoding=False, output_color_space="ProPhoto RGB")
    hashes = []
    with Engine(dylib=dylib, resources=dylib.parent.parent / "resources") as engine, \
            engine.open(image, params) as session:
        for index, strength in enumerate((100, 50, 0, 100) if tier == "live" else (100,)):
            if index:
                session.set_params({"film_strength": strength})
            result, _ = session.render(tier, reprint=index > 0)
            if index == 0:
                pool = engine.memory_report()["pool"]
            assert result.dtype == np.uint16 and result.shape[2] == 4
            h, w, _ = image.shape
            scale = min(1.0, edge / max(w, h)) if tier != "full" else 1.0
            assert result.shape[:2] == (max(1, int(h * scale)), max(1, int(w * scale))), result.shape
            hashes.append(hashlib.sha256(result).hexdigest())
        if scan and tier == "live":
            assert hashes[-1] == hashes[0], "reprint at restored strength changed the result"
    return hashes, int(pool["frame_high_water_bytes"]), int(pool["total_bytes"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dylib", type=Path,
                        default=Path(__file__).resolve().parents[1] / "build/libspektrafilm_engine.dylib")
    parser.add_argument("--before", type=Path)
    parser.add_argument("--large", action="store_true")
    args = parser.parse_args()
    cases = [
        # width, height, edge, tier, digital scan, check scratch bound
        (4301, 2903, 800, "live", True, True),
        (3201, 1029, 800, "live", True, False),  # 257 output rows: final band has just one
        (121, 2137, 800, "live", True, False),
        (4096, 253, 1600, "live", False, False),  # live image reused for metering
        (899, 851, 800, "live", True, False),  # both FIR radii round to zero
        (4, 990, 800, "live", True, False),  # only horizontal FIR
        (990, 4, 800, "live", True, False),  # only vertical FIR
        (4415, 653, 3400, "preview", True, False),
        (2113, 411, 0, "full", True, False),  # full image untouched; meter resizes
    ]
    if args.large:
        cases.append((9504, 6336, 2560, "live", True, True))
    for w, h, edge, tier, scan, check in cases:
        image = source(w, h)
        hashes, live, total = probe(args.dylib, image, edge or 1600, tier, scan)
        label = f"{w}x{h} {tier} {edge} scan={scan}: high water {live:,}, pool {total:,}"
        if args.before:
            reference, old_live, old_total = probe(args.before, image, edge or 1600, tier, scan)
            assert reference == hashes, (label, reference, hashes)
            label += f" (was {old_live:,}, {old_total:,}); {len(hashes)} RGBA16 matches"
        if check:
            # At these ratios, even *one* source-sized RGB32 scratch plane
            # exceeds the whole desired temporary pool including the print.
            assert live < image.nbytes and total < image.nbytes, label
        print(label, flush=True)
        del image


if __name__ == "__main__":
    main()
