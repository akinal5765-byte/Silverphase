"""Portable C++20 setup/patch regression. Add --metal RESOURCES for the app ABI."""
import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "engine/tools"))
from cine_print_balance import probe
from import_negs_stocks import PRINTS, PRODUCT, load

CATALOG = ROOT / "modern_UI/Spektrafilm/Spektrafilm/Resources/StockCatalog.json"
PRINT_IDS = [stock + "_negs" for stock in PRINTS]
CONTROL = "kodak_2383"
# Simulated linear sRGB for a warm patch (0.184, 0.09936, 0.0552).
# Order: CP30, 3513DI, 3514DI, 3521XD, 3523XD, 2383. No spatial effects,
# display transform, grain or glare. Regression values, not physical targets.
REFERENCES = {
    "kodak_vision3_250d": [
        (0.161124, 0.064094, 0.015774), (0.161238, 0.072797, 0.032060), (0.175967, 0.064699, 0.008153),
        (0.180318, 0.087536, 0.035425), (0.174401, 0.062180, 0.006043), (0.176456, 0.066778, 0.011596),
    ],
    "kodak_vision3_500t": [
        (0.140217, 0.060244, 0.014144), (0.139675, 0.069567, 0.030319), (0.151303, 0.060750, 0.007694),
        (0.161929, 0.083766, 0.033539), (0.150496, 0.058359, 0.005647), (0.151951, 0.063409, 0.010580),
    ],
    "fujifilm_eterna_250d_negs": [
        (0.188095, 0.063894, 0.010329), (0.186026, 0.070764, 0.025920), (0.209235, 0.065117, 0.004567),
        (0.204851, 0.087096, 0.028756), (0.207798, 0.062072, 0.002293), (0.201423, 0.067459, 0.006695),
    ],
    "kodak_portra_400": [
        (0.159040, 0.057620, 0.012094), (0.156302, 0.064026, 0.023820), (0.172430, 0.057758, 0.004424),
        (0.178422, 0.079336, 0.026530), (0.172366, 0.054793, 0.002271), (0.175256, 0.059378, 0.008160),
    ],
    "agfa_portrait_xps_160_negs": [
        (0.172108, 0.046348, 0.008117), (0.171484, 0.055765, 0.016060), (0.194953, 0.053096, 0.000880),
        (0.195499, 0.072497, 0.017742), (0.192958, 0.049632, -0.000988), (0.188109, 0.050962, 0.003853),
    ],
}


def host():
    stocks = load(CATALOG)["stocks"]
    by_id = {stock["id"]: stock for stock in stocks}
    assert len(stocks) == len(by_id) == 91
    films = [s for s in stocks if s["stage"] == "filming"]
    negatives = {s["id"] for s in films if s["type"] == "negative"}
    assert len(films) == 77 and len(negatives) == 57
    assert not any(s["targetPrint"] in PRINT_IDS for s in films)
    eterna = [s for s in films if s["id"].startswith("fujifilm_eterna_") and s["id"].endswith("_negs")]
    assert len(eterna) == 5 and all(s["targetPrint"] == CONTROL for s in eterna)
    assert by_id[CONTROL]["hasHighlightExpansion"] and by_id[CONTROL]["hasPreviewLUT"]
    assert not any("3512" in sid for sid in by_id)
    database = load(PRODUCT / "neutral_print_filters.json")
    for sid in PRINT_IDS:
        stock = by_id[sid]
        assert (stock["stage"], stock["support"], stock["use"]) == ("printing", "film", "cine")
        assert not any(stock[k] for k in ("targetPrint", "pairedFilm", "nominalSpeed", "speedUnit",
                                           "speedSource", "hasPreviewLUT", "hasHighlightExpansion"))
        assert set(database[sid]["TH-KG3"]) == negatives
    results = {}
    for film, paper, metrics in probe(database, negatives):
        results[film, paper] = metrics
        if paper == CONTROL:
            continue
        m, y, mid, solved, ramp, adjusted, held, holdout = metrics[:8]
        assert 0 < m < 200 and 0 < y < 200 and solved <= 1e-5
        assert mid < 0.05 and (mid < 1e-5 or adjusted >= ramp or holdout >= held), (film, paper, metrics)
    assert all((film, paper) in results for film in negatives for paper in PRINT_IDS)
    for film, expected in REFERENCES.items():
        for paper, target in zip([*PRINT_IDS, CONTROL], expected, strict=True):
            rgb = results[film, paper][-3:]
            assert max(abs(x-y) for x, y in zip(rgb, target)) < 0.0001, (film, paper, rgb, target)
    print("PASS: 91 IDs, 285 cine print pairs, 30 warm patch references including 2383")


def metal(resources):
    """Exercise stock changes, database solve, cached reprints and return to 2383."""
    import numpy as np
    from negs_darkroom import Engine, CHART, COMMON, probe as check_chart
    filters = load(resources / "engine/neutral_print_filters.json")
    with Engine(resources=resources / "engine") as engine:
        for film in REFERENCES:
            with engine.open(CHART, COMMON | dict(film_stock=film, print_stock=CONTROL)) as session:
                original, _ = session.render("full")
                signatures = {original.tobytes()}
                for paper in PRINT_IDS:
                    session.set_params(dict(print_stock=paper))
                    assert session.get_params()["print_stock"] == paper
                    pack = session.solve("filter_pack")["solved_params"]
                    np.testing.assert_allclose([pack[c + "_filter_neutral"] for c in "cmy"],
                                               filters[paper]["TH-KG3"][film], atol=1e-5)
                    image, report = session.render("full", reprint=True)
                    assert report.negative_was_cached
                    patches = check_chart(image, film, paper)
                    assert np.ptp(patches[0, 4]) < .04, (film, paper)
                    signatures.add(image.tobytes())
                    session.set_params({"extended_dynamic_range": True})
                    np.testing.assert_array_equal(image, session.render("full", reprint=True)[0])
                    session.set_params({"extended_dynamic_range": False})
                assert len(signatures) == 6
                session.set_params(dict(print_stock=CONTROL))
                np.testing.assert_array_equal(original, session.render("full", reprint=True)[0])
    print("PASS: Metal reprints and 2383 round trips")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metal", type=Path, metavar="RESOURCES")
    args = parser.parse_args()
    host()
    if args.metal:
        metal(args.metal)
