#!/usr/bin/env python3
"""Import the pinned, new Negs datasheet camera films only; not its stock library.
Run with Python 3.11+ and a clean checkout: python3 engine/tools/import_negs_stocks.py /path/to/negs
After import regenerate StockCatalog.json with modern_UI/Spektrafilm/Tools/gen-catalog.py.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
try:
    import tomllib
except ModuleNotFoundError:
    from pip._vendor import tomli as tomllib  # macOS CLT Python 3.9

REV = "9a96e5cc2621554efca6f4331a9ac3638e301e2b"
URL = "https://github.com/noahhaasis/negs"
PRODUCT = Path(__file__).resolve().parents[1] / "resources_product"
FIELDS = ("gamma_samelayer_rgb", "gamma_interlayer_r_to_gb", "gamma_interlayer_g_to_rb", "gamma_interlayer_b_to_rg")

def load(path):
    return json.loads(path.read_text())

def save(path, doc, indent):
    path.write_text(json.dumps(doc, ensure_ascii=False, indent=indent, allow_nan=False) + "\n")

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def main(source):
    rev = subprocess.check_output(["git", "-C", source, "rev-parse", "HEAD"], text=True).strip()
    if rev != REV or subprocess.check_output(["git", "-C", source, "status", "--porcelain", "--", "data"]):
        raise SystemExit("Expected a clean pinned Negs data checkout: " + REV)
    base = source / "data"
    couplers = tomllib.loads((base / "presets/couplers.toml").read_text())
    papers = load(base / "filters/neutral_print_filters.json")
    neutral_file = PRODUCT / "neutral_print_filters.json"
    neutral = load(neutral_file)
    profiles = {}
    recipes = {sid: (path, recipe) for path in sorted((base / "profile-sources").glob("*/recipe.json"))
               for sid, recipe in load(path).get("stocks", {}).items()}
    for src in sorted((base / "profiles").glob("*.json")):
        doc = load(src)
        info, meta = doc["info"], doc["metadata"]
        if meta["version"] != "negs-datasheet-1" or info["stage"] != "filming":
            continue
        sid = src.stem
        key = sid + "_negs"
        assert info["stock"] == sid and info["channel_model"] == "color"
        path, recipe = recipes[sid]
        speed = recipe.get("iso") or recipe.get("ei")
        if not speed:
            heading = re.search(r"ISO\s+(\d+)", recipe.get("datasheet_heading", ""))
            speed = int(heading[1]) if heading else {
                "fujifilm_eterna_250": 250, "fujifilm_eterna_250d": 250, "fujifilm_eterna_400": 400,
                "fujifilm_eterna_vivid_160": 160, "fujifilm_eterna_vivid_250d": 250,
            }[sid]
        info.update(stock=key, name=info["name"] + " (Negs)")
        meta["silverphase_source"] = URL + "/blob/" + REV + "/" + str(src.relative_to(source))
        meta["silverphase_adaptation"] = "Namespaced stock ID; retained measured arrays/window and embedded the effective Negs DIR matrix. Grain, halation and scanning use Silverphase's renderer."
        meta["silverphase_nominal_speed"] = int(speed)
        meta["silverphase_speed_source"] = URL + "/blob/" + REV + "/" + str(path.relative_to(source))
        preset = couplers["defaults"]["color"][info["type"]]
        if info["use"] == "cine":
            light = "tungsten" if info["reference_illuminant"].lower().startswith("t") else "daylight"
            preset = {**preset, **preset["cine"][light]}
        preset = {**preset, **couplers.get(sid, {})}
        doc["data"]["dir_couplers_gamma"] = [v for f in FIELDS for v in preset[f]]
        out = PRODUCT / "profiles" / (key + ".json")
        save(out, doc, None)
        profiles["profiles/" + out.name] = digest(src)
        for paper in neutral.keys() & papers.keys():
            if paper == "ilford_multigrade_iv_rc":
                continue  # fixed-grade monochrome paper, no source colour calibration
            neutral[paper]["TH-KG3"][key] = papers[paper]["TH-KG3"][sid]
    assert len(profiles) == 23
    save(neutral_file, neutral, 1)
    upstream = load(PRODUCT / "UPSTREAM.json")
    upstream["negs_datasheet_films"] = {"repository": URL, "commit": REV, "license": "CC BY-SA 4.0",
        "notice": "NEGS-PROFILES-NOTICE.md", "upstream_profile_sha256": profiles}
    for name in [*profiles, "neutral_print_filters.json", "NEGS-PROFILES-NOTICE.md"]:
        upstream["sha256"][name] = digest(PRODUCT / name)
    save(PRODUCT / "UPSTREAM.json", upstream, 2)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    main(parser.parse_args().source.resolve())
