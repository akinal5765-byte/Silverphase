"""Metal acceptance for the experimental Film Colour switch.

Run with: python3 engine/tests/film_colour.py (after engine/build.sh dylib).
To compare exact default pixels with pre-change main d1444d2, build that
checkout separately with the same toolchain, and add --baseline CHECKOUT.
Each checkout's dylib is loaded with its own resources and Metal shaders.
"""
import argparse
from pathlib import Path

import numpy as np
from spk_ctypes import Engine


def engine_at(root):
    path = root.resolve() / "engine"
    return Engine(dylib=path / "build" / "libspektrafilm_engine.dylib",
                  resources=path / "resources")


def compare_default(baseline, candidate, source, common):
    for edge_on in (False, True):
        recipe = common | {"overscan_active": edge_on, "overscan_format": "135",
                           "overscan_frame_seed": 412, "overscan_camera_seed": 123}
        # Intentionally omit film_colour_active from both: the old engine
        # doesn't know it, and the new engine must default to the old result.
        with baseline.open(source, recipe) as session:
            expected, _ = session.render("full")
        with candidate.open(source, recipe) as session:
            observed, _ = session.render("full")
        assert np.array_equal(expected, observed), f"pre-change pixels differ (edge={edge_on})"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="separately built pre-change checkout")
    args = parser.parse_args()
    candidate = Path(__file__).resolve().parents[2]
    if args.baseline and args.baseline.resolve() == candidate:
        parser.error("--baseline must be a different checkout")
    y, x = np.mgrid[:128, :192].astype(np.float32)
    source = np.stack((0.09 + x / 320, 0.20 + y / 640, 0.11 + x / 1024), axis=2)
    source[52:70, 90:105] = (0.95, 0.80, 0.70)
    common = {
        "film_stock": "kodak_portra_400", "print_stock": "kodak_supra_endura",
        "input_color_space": "ProPhoto RGB", "input_cctf_decoding": False,
        "output_color_space": "ProPhoto RGB", "output_cctf_encoding": False,
        "grain_active": False, "halation_active": False, "overscan_active": False,
        "glare_active": False, "auto_exposure": False,
    }

    with engine_at(candidate) as engine:
        if args.baseline:
            with engine_at(args.baseline) as baseline:
                compare_default(baseline, engine, source, common)
            print("PASS: exact pre-change default pixels, with and without film edge")
        else:
            print("SKIP pre-change pixel comparison: no --baseline checkout")
        with engine.open(source, common) as session:
            implicit, _ = session.render("full")
            session.set_params({"film_colour_active": True})
            on, _ = session.render("full", reprint=True)
            assert np.array_equal(implicit, on), "implicit and explicit candidate defaults differ"
            session.set_params({"film_colour_active": False})
            clean, _ = session.render("full", reprint=True)
            np.testing.assert_allclose(clean[:, :, :3] / 65535.0, source, rtol=0, atol=2e-4)
            session.set_params({"film_colour_active": True, "film_concentration": 0})
            grey, _ = session.render("full", reprint=True)
            assert np.max(np.ptp(grey[:, :, :3], axis=2)) == 0
            session.set_params({"film_concentration": 150})
            dense, _ = session.render("full", reprint=True)
            assert not np.array_equal(dense, on)
            interior = np.all((on[:, :, :3] > 0) & (on[:, :, :3] < 65535), axis=2)
            y = np.array([.28804, .71187, .00009])
            assert interior.any()
            for result in [grey, dense]:
                np.testing.assert_allclose(result[interior, :3] @ y, on[interior, :3] @ y, atol=3)
            session.set_params({"film_concentration": 100, "film_strength": 50})
            half, _ = session.render("full", reprint=True)
            np.testing.assert_allclose(half, (clean.astype(float) + on) / 2, atol=1)
            session.set_params({"film_colour_active": False, "film_strength": 100})
            session.set_params({"print_contrast": 1.3, "auto_exposure": True})
            ignored, _ = session.render("full", reprint=True)
            assert np.array_equal(ignored, clean), "paper contrast/auto meter affected neutral base"
            session.set_params({"auto_exposure": False, "exposure_compensation_ev": 1})
            bright, _ = session.render("full", reprint=True)
            np.testing.assert_allclose(bright[:, :, :3] / 65535.0, np.minimum(2 * source, 1),
                                       rtol=0, atol=2e-4)
            session.set_params({"exposure_compensation_ev": 0, "camera_prep_exposure_ev": -1})
            prepared, _ = session.render("full", reprint=True)
            np.testing.assert_allclose(prepared[:, :, :3] / 65535.0, 0.5 * source,
                                       rtol=0, atol=2e-4)
            session.set_params({"camera_prep_exposure_ev": 0, "camera_prep_saturation": -70,
                                "camera_local_tone_darks": 35})
            adjusted, _ = session.render("full", reprint=True)
            assert not np.array_equal(adjusted, clean), "spatial prep/saturation disappeared"
            session.set_params({"print_contrast": 1.0, "camera_prep_saturation": 0,
                                "camera_local_tone_darks": 0, "film_colour_active": True})
            restored, _ = session.render("full", reprint=True)
            assert np.array_equal(restored, implicit), "restoring colour did not restore the look"

        def image(**delta):
            with engine.open(source, common | {"film_colour_active": False} | delta) as session:
                return session.render("full")[0]

        textured = image(grain_active=True, grain_size_scale=2, film_format_mm=4)
        rect = image(halation_active=True, antihalation_mode="none", halation_amount=3, film_format_mm=4)
        edged = image(overscan_active=True, overscan_format="135")
        for tag, output in (("grain", textured), ("halation", rect)):
            assert output.shape == clean.shape and not np.array_equal(clean, output), tag
        # Packed 16-bit output clips to its output range. Compare hue only
        # before that clipping boundary: a gain cannot undo a clipped channel.
        packed = textured[:, :, :3]
        unclipped = np.all((packed > 0) & (packed < 65535), axis=2)
        assert np.count_nonzero(unclipped) > source.shape[0] * source.shape[1] * 0.8
        gains = packed[unclipped].astype(np.float32) / 65535.0 / source[unclipped]
        assert np.max(np.ptp(gains, axis=1)) < 0.002, "grain shifts hue before clipping"
        assert edged.shape[0] * edged.shape[1] > clean.shape[0] * clean.shape[1]
        # Exercise the stock tint, edge imprints and holes, not merely the size.
        # One orientation carries the two long ribbons on the sides; the other
        # carries them on top and bottom. The filed carrier is thinner.
        for src in (source, np.ascontiguousarray(source.transpose(1, 0, 2))):
            for mode in ("strip", "filed"):
                recipe = common | {"overscan_active": True, "overscan_format": "135",
                                   "overscan_mode": mode, "overscan_edge_text": "KODAK PORTRA 400",
                                   "overscan_camera_seed": 123, "overscan_frame_seed": 412}
                with engine.open(src, recipe) as session:
                    normal, _ = session.render("full")
                    session.set_params({"film_colour_active": False})
                    neutral, _ = session.render("full", reprint=True)
                    again, _ = session.render("full", reprint=True)
                assert normal.shape == neutral.shape and np.array_equal(again, neutral)
                h, w = normal.shape[:2]
                percent = 6 if mode == "strip" else 2
                left, top = max(w * percent // 100, 1), max(h * percent // 100, 1)
                # Separate Metal packing kernels can differ by one code value.
                difference = np.abs(normal.astype(np.int32) - neutral.astype(np.int32))
                side_ribbons = difference[:, :left].max() <= 1 and difference[:, -left:].max() <= 1
                top_ribbons = difference[:top].max() <= 1 and difference[-top:].max() <= 1
                assert side_ribbons or top_ribbons, ("scanned ribbon changed", src.shape, mode)
                assert not np.array_equal(normal[h//3:2*h//3, w//3:2*w//3],
                                          neutral[h//3:2*h//3, w//3:2*w//3])
        all_fx = dict(grain_active=True, halation_active=True, overscan_active=True)
        assert np.array_equal(image(**all_fx), image(**all_fx, striped=True, strip_rows=32))
    print("PASS: candidate default toggle, neutral pixels, independent effects, and render entry-point parity")


if __name__ == "__main__":
    main()
