#!/usr/bin/env python3
"""Import pinned Negs datasheet camera films (REV) or cine prints (--prints, PRINT_REV).
With Python 3.11+ and a clean checkout (also C++20 for --prints):
    python3 engine/tools/import_negs_stocks.py [--prints] /path/to/negs
After import regenerate StockCatalog.json with modern_UI/Spektrafilm/Tools/gen-catalog.py.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

from cine_print_balance import calibrate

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

PRINT_REV = "1eeef5410c3150cf0e1877e42bbb5588f04a8adc"
PRINTS = ("agfa_print_cp30", "fujifilm_eterna_cp_3513di", "fujifilm_eterna_cp_3514di",
          "fujifilm_eterna_cp_3521xd", "fujifilm_eterna_cp_3523xd")


def negatives():
    """Map public negative IDs to Negs. None means a local silver stock."""
    base = PRODUCT.parent / "resources/profiles"
    suffix = load(PRODUCT / "UPSTREAM.json")["experimental_film_adoption"]["id_suffix"]
    for path in sorted([*base.glob("*.json"), *(PRODUCT / "profiles").glob("*.json")]):
        doc = load(path)
        info = doc["info"]
        if "derived_from" in doc:
            # CineStill 800T uses Silverphase's Vision3 500T measurements.
            info = {**load(base / (doc["derived_from"] + ".json"))["info"], **info}
        if info["stage"] == "filming" and info["type"] == "negative":
            stock = doc.get("derived_from", path.stem).removesuffix("_negs").removesuffix(suffix)
            yield path.stem, stock if info.get("channel_model", "color") == "color" else None


def import_prints(source):
    base = source / "data"
    filters = base / "filters/neutral_print_filters.json"
    database = load(filters)
    neutral_file = PRODUCT / "neutral_print_filters.json"
    neutral = load(neutral_file)
    profiles, inputs = {}, {filters, base / "SPEKTRAFILM_LICENSE.txt", base / "CHANGELOG.txt"}
    films = dict(negatives())
    for sid in PRINTS:
        agfa = sid.startswith("agfa_")
        folder = base / "profile-sources" / ("agfa-print" if agfa else "fujifilm-print")
        recipe = folder / "recipe.json"
        report = folder / sid / "build_report.json"
        checks = folder / "calibration" / ("cp30_runtime_checks.json" if agfa else "eterna_cp_runtime_checks.json")
        inputs.update([recipe, report, checks, folder / "README.md", folder / sid / "extraction.json"])
        src = base / "profiles" / (sid + ".json")
        doc = load(src)
        info, meta = doc["info"], doc["metadata"]
        assert info["stock"] == sid and meta["version"] == "negs-datasheet-1"
        assert (info["stage"], info["support"], info["use"], info["channel_model"]) == ("printing", "film", "cine", "color")
        assert (info["reference_illuminant"], info["viewing_illuminant"], info["target_print"]) == ("TH-KG3", "K75P", None)
        assert "CC BY-SA 4.0" in meta["license"] and meta["citation"]
        assert load(recipe)["stocks"][sid]["print_reference_film"] == "kodak_vision3_250d"
        assert load(report)["check5_pass"]
        # CP30's shipped dye chart is divided by 3, not peak-normalized.
        reference = load(checks)["prints"][sid + (" (build_div3)" if agfa else f" ({sid})")]
        packs = database[sid]["TH-KG3"]
        for film, result in reference.items():
            assert len(packs[film]) == 3 and max(abs(a-b) for a, b in zip(result["filters"], packs[film])) < 0.03
        key = sid + "_negs"
        info.update(stock=key, name=info["name"] + " (Negs)")
        meta["silverphase_source"] = URL + "/blob/" + PRINT_REV + "/" + str(src.relative_to(source))
        meta["silverphase_adaptation"] = "Namespaced ID and display name. Original print spectra, normalization and curves retained."
        out = PRODUCT / "profiles" / (key + ".json")
        save(out, doc, None)
        profiles["profiles/" + out.name] = digest(src)
        # Double-X is just a starting estimate for spectrally flat silver negatives.
        neutral[key] = {"TH-KG3": {film: packs[stock or "kodak_doublex"] for film, stock in films.items()}}
    adjusted = calibrate(neutral, films)
    save(neutral_file, neutral, 1)
    upstream = load(PRODUCT / "UPSTREAM.json")
    upstream["negs_datasheet_prints"] = {
        "repository": URL, "commit": PRINT_REV, "license": "CC BY-SA 4.0",
        "notice": "NEGS-PROFILES-NOTICE.md", "upstream_profile_sha256": profiles,
        "calibration": {"illuminant": "TH-KG3", "reference": "kodak_vision3_250d", "reference_cmy": [0, 50, 50],
                        "colour_pairs": len(PRINTS) * sum(v is not None for v in films.values()),
                        "refined_colour_pairs": adjusted,
                        "silver_pairs": len(PRINTS) * sum(v is None for v in films.values())},
        "source_sha256": {str(p.relative_to(source)): digest(p) for p in sorted(inputs)},
    }
    for name in [*profiles, "neutral_print_filters.json", "NEGS-PROFILES-NOTICE.md"]:
        upstream["sha256"][name] = digest(PRODUCT / name)
    save(PRODUCT / "UPSTREAM.json", upstream, 2)


def main(source, prints):
    expected = PRINT_REV if prints else REV
    rev = subprocess.check_output(["git", "-C", source, "rev-parse", "HEAD"], text=True).strip()
    if rev != expected or subprocess.check_output(["git", "-C", source, "status", "--porcelain", "--", "data"]):
        raise SystemExit("Expected a clean pinned Negs data checkout: " + expected)
    if prints:
        return import_prints(source)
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
            if paper == "ilford_multigrade_iv_rc" or paper.endswith("_negs"):
                continue  # grade pack and independently pinned print calibration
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
    parser.add_argument("--prints", action="store_true")
    args = parser.parse_args()
    main(args.source.resolve(), args.prints)
