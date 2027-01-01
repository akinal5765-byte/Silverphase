"""Exercise the adopted Negs materials in Silverphase's own darkroom.

Build the dylib and stage the public bundle as described in negs_stocks.py.
This is a synthetic Metal route/invalidation regression, not a measured
colour or film-characterisation reference. Reversals only support direct
scan; Cineon is exercised through the export API and legacy canvas route.
"""
import argparse
import json
from pathlib import Path

import numpy as np

from negs_stocks import DEFAULT
from spk_ctypes import Engine, EngineError

P = 16
STOPS = np.arange(-4, 7, dtype=np.float32)
# Neutral, warm, yellow, green and blue, in scene-linear RGB.
PATCHES = np.array([[1, 1, 1], [1, .54, .30], [1, .72, .13],
                    [.16, 1, .23], [.12, .32, 1]], np.float32)
CHART = (.184 * PATCHES[:, None, :] * np.exp2(STOPS[None, :, None])).repeat(P, 0).repeat(P, 1)
COMMON = dict(auto_exposure=False, grain_active=False, halation_active=False,
              glare_active=False, scanner_sharpening_amount=0,
              extended_dynamic_range=False, input_color_space="sRGB",
              input_cctf_decoding=False, output_color_space="sRGB",
              output_cctf_encoding=True, film_colour_active=True)


def probe(image, sid, route, negative=False, neutral_tolerance=None):
    assert image.shape == (*CHART.shape[:2], 4), (sid, route)
    rgb = image[P//2::P, P//2::P, :3].astype(float) / 65535
    assert np.isfinite(rgb).all(), (sid, route)
    gray = rgb[0].mean(axis=1)
    signed = -gray if negative else gray
    # Allow a saturated shoulder, especially for Cineon and reversal stocks.
    # Require real shadow-to-highlight separation and strictly increasing
    # interior exposures rather than requiring an impossible unbounded TIFF.
    assert np.diff(signed).min() >= -1 / 65535, (sid, route, gray)
    assert np.diff(signed[1:8]).min() > .001, (sid, route, gray)
    assert signed[-1] - signed[0] > .25, (sid, route, gray)
    if neutral_tolerance is not None:
        assert np.ptp(rgb[0], axis=1).max() < neutral_tolerance, (sid, route, rgb[0])
    warm, yellow, green, blue = rgb[1:, 4]
    if negative:
        # Direct negative is mask-bearing transmittance, not a neutral or
        # display-positive image. Compare channels across patches instead of
        # expecting blue to dominate an orange-masked negative.
        assert warm[2] > blue[2] and blue[0] > warm[0], (sid, route, rgb[1:, 4])
        assert green[1] < warm[1], (sid, route, rgb[1:, 4])
    else:
        assert warm[0] > warm[1] > warm[2], (sid, route, warm)
        assert yellow[:2].min() > yellow[2] + .05, (sid, route, yellow)
        assert np.argmax(green) == 1 and np.argmax(blue) == 2, (sid, route, green, blue)
    return rgb


def run(resources, color_space):
    stocks = json.loads((resources / "StockCatalog.json").read_text())["stocks"]
    selected = [s for s in stocks if s["stage"] == "filming" and s["id"].endswith("_negs")]
    assert len(selected) == 23
    assert sum(s["type"] == "positive" for s in selected) == 7
    outputs = {name: set() for name in ("digital", "direct-negative", "cineon", "direct-positive")}
    with Engine(resources=resources / "engine") as engine:
        for stock in selected:
            sid = stock["id"]
            positive = stock["type"] == "positive"
            recipe = COMMON | dict(film_stock=sid, scan_film=positive,
                                   input_color_space=color_space, output_color_space=color_space)
            if not positive:
                recipe["print_stock"] = stock["targetPrint"]
            with engine.open(CHART, recipe) as session:
                base, _ = session.render("full")

                def change(**values):
                    session.set_params(values)
                    pixels, report = session.render("full", reprint=True)
                    assert report.negative_was_cached, (sid, values)
                    return pixels

                if positive:
                    outputs["direct-positive"].add(probe(base, sid, "reversal", neutral_tolerance=.04).tobytes())
                    np.testing.assert_array_equal(base, change(print_stock="kodak_endura_premier"), err_msg=sid)
                    # Direct wins over stale negative-route flags. The current
                    # export API explicitly rejects positive film instead of
                    # inventing a negative to invert.
                    np.testing.assert_array_equal(base, change(digital_scan=True, digital_intermediate=True), err_msg=sid)
                    try:
                        session.render_digital_intermediate()
                    except EngineError as error:
                        assert "slide film" in str(error), (sid, error)
                    else:
                        raise AssertionError((sid, "reversal accepted Cineon"))
                    print(sid, "reversal direct / Cineon rejected PASS", flush=True)
                    continue

                target = stock["targetPrint"]
                alternate = "kodak_endura_premier" if target != "kodak_endura_premier" else "kodak_supra_endura"
                digital = change(digital_scan=True)
                outputs["digital"].add(probe(digital, sid, "digital", neutral_tolerance=.008).tobytes())
                assert not np.array_equal(base, digital), sid

                cineon, meta = session.render_digital_intermediate()
                assert meta == dict(encoding="cineon", primaries=color_space, printing_density_paper=target), (sid, meta)
                outputs["cineon"].add(probe(cineon, sid, "Cineon", neutral_tolerance=.008).tobytes())
                # Export is a probe and must not mutate the editing route.
                np.testing.assert_array_equal(digital, session.render("full")[0], err_msg=sid)
                # Only optical printing consumes the selected paper. Cineon
                # reads the film's declared target-paper densities in both
                # export and legacy-preview paths, not the canvas selection.
                np.testing.assert_array_equal(digital, change(print_stock=alternate), err_msg=sid)
                other_di, other_meta = session.render_digital_intermediate()
                np.testing.assert_array_equal(cineon, other_di, err_msg=sid)
                assert meta == other_meta, sid
                np.testing.assert_array_equal(cineon, change(digital_intermediate=True), err_msg=sid)
                np.testing.assert_array_equal(digital, change(digital_intermediate=False), err_msg=sid)
                # Digitally developed exposure and warmth must operate on all
                # imported negatives rather than merely drawing a stock name.
                changed = change(scan_exposure_ev=1, scan_warmth=20)
                assert not np.array_equal(changed, digital), sid
                np.testing.assert_array_equal(digital, change(scan_exposure_ev=0, scan_warmth=0), err_msg=sid)

                direct = change(scan_film=True, digital_scan=False)
                outputs["direct-negative"].add(probe(direct, sid, "negative direct", negative=True).tobytes())
                np.testing.assert_array_equal(direct, change(print_stock=target), err_msg=sid)
                np.testing.assert_array_equal(base, change(scan_film=False), err_msg=sid)
                # A paper-only switch must still change the optical render:
                # otherwise equal digital outputs might hide a dead switch.
                assert not np.array_equal(base, change(print_stock=alternate)), sid
                print(sid, "digital / negative direct / Cineon / paper roundtrip PASS", flush=True)
    for route, expected in (("digital", 16), ("direct-negative", 16), ("cineon", 16), ("direct-positive", 7)):
        assert len(outputs[route]) == expected, (route, "missing or repeated renders")
    print(f"Negs darkroom ({color_space}): 55 distinct stock/route outputs PASS", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resources", type=Path, default=DEFAULT)
    parser.add_argument("--color-space", choices=("sRGB", "ProPhoto RGB"),
                        help="By default, exercise both sRGB and the apps’ working space.")
    args = parser.parse_args()
    for space in (args.color_space,) if args.color_space else ("sRGB", "ProPhoto RGB"):
        run(args.resources, space)
