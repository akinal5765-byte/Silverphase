"""Smoke-render every new Negs stock through the public engine and catalog route.

Build 'engine/build.sh dylib' and stage the same resources as the hosts with
'SILVERPHASE_LOCAL_MATERIALS=0 engine/build.sh bundle' before running.
"""
import argparse
import json
from pathlib import Path

import numpy as np

from spk_ctypes import Engine

ROOT = Path(__file__).resolve().parents[2]
DEFAULT = ROOT / "modern_UI/Spektrafilm/Spektrafilm/Resources"

def run(resources):
    stocks = json.loads((resources / "StockCatalog.json").read_text())["stocks"]
    engine = Engine(resources=resources / "engine")
    # Neutral patches plus chromatic patches catch flat/grey fallback renders.
    patches = [[v] * 3 for v in (0.035, 0.09, 0.184, 0.36, 0.65)] + [
        [0.38, 0.10, 0.10], [0.10, 0.38, 0.10], [0.10, 0.10, 0.38]]
    pixels = np.tile(np.repeat(np.array(patches, dtype=np.float32), 24, axis=0)[None], (48, 1, 1))
    rows = []
    try:
        for stock in (s for s in stocks if s["stage"] == "filming" and s["id"].endswith("_negs")):
            sid = stock["id"]
            positive = stock["type"] == "positive"
            recipe = dict(film_stock=sid, scan_film=positive, auto_exposure=False,
                          grain_active=False, halation_active=False, glare_active=False,
                          scanner_sharpening_amount=0)
            if not positive:
                recipe["print_stock"] = stock["targetPrint"]
            with engine.open(pixels, recipe) as session:
                assert session.reply["params"]["film_stock"] == sid, sid
                if not positive:
                    assert session.reply["params"]["print_stock"] == stock["targetPrint"], sid
                image, _ = session.render("full")
            assert image.shape == (48, 192, 4), sid
            rgb = image[24, 12::24, :3].astype(float) / 65535
            assert (np.diff(rgb[:5].mean(axis=1)) > 0).all(), (sid, rgb[:5])
            assert np.ptp(rgb[2]) < 0.04, (sid, "neutral midgray", rgb[2])
            assert all(np.argmax(rgb[5 + c]) == c for c in range(3)), (sid, rgb[5:])
            print(sid, "neutral RGB", np.round(rgb[2], 3), flush=True)
            rows.append(rgb.tobytes())
    finally:
        engine.close()
    assert len(rows) == len(set(rows)) == 23, "missing, repeated or fallback render"

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resources", type=Path, default=DEFAULT)
    run(parser.parse_args().resources)
