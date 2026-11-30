"""Metal acceptance for the experimental Film Colour switch.

Run with: python3 engine/tests/film_colour.py (after engine/build.sh dylib).
"""
import numpy as np
from spk_ctypes import Engine


def main():
    y, x = np.mgrid[:128, :192].astype(np.float32)
    source = np.stack((0.09 + x / 320, 0.20 + y / 640, 0.11 + x / 1024), axis=2)
    source[52:70, 90:105] = (0.95, 0.80, 0.70)
    common = {
        "film_stock": "kodak_portra_400", "print_stock": "kodak_supra_endura",
        "input_color_space": "ProPhoto RGB", "input_cctf_decoding": False,
        "output_color_space": "ProPhoto RGB", "output_cctf_encoding": False,
        "grain_active": False, "halation_active": False, "overscan_active": False,
        "glare_active": False, "grain_sampler": "exact", "auto_exposure": False,
    }

    with Engine() as engine:
        with engine.open(source, common) as session:
            legacy, _ = session.render("full")
            session.set_params({"film_colour_active": True})
            on, _ = session.render("full", reprint=True)
            assert np.array_equal(legacy, on), "default path changed"
            session.set_params({"film_colour_active": False})
            clean, _ = session.render("full", reprint=True)
            np.testing.assert_allclose(clean[:, :, :3] / 65535.0, source, rtol=0, atol=2e-4)
            session.set_params({"print_contrast": 1.3, "exposure_compensation_ev": 1})
            ignored, _ = session.render("full", reprint=True)
            assert np.array_equal(ignored, clean), "darkroom controls leaked into neutral base"
            session.set_params({"print_contrast": 1.0, "exposure_compensation_ev": 0,
                                "film_colour_active": True})
            restored, _ = session.render("full", reprint=True)
            assert np.array_equal(restored, legacy), "restoring colour did not restore the look"

        def image(**delta):
            with engine.open(source, common | {"film_colour_active": False} | delta) as session:
                return session.render("full")[0]

        textured = image(grain_active=True, grain_size_scale=2, film_format_mm=4)
        rect = image(halation_active=True, antihalation_mode="none", halation_amount=3)
        edged = image(overscan_active=True, overscan_format="135")
        for tag, output in (("grain", textured), ("halation", rect)):
            assert output.shape == clean.shape and not np.array_equal(clean, output), tag
        gains = textured[20:-20, 20:-20, :3].astype(np.float32) / 65535.0 / source[20:-20, 20:-20]
        assert np.max(np.abs(gains[:, :, 0] - gains[:, :, 1])) < 0.002, "grain shifts hue"
        assert edged.shape[0] * edged.shape[1] > clean.shape[0] * clean.shape[1]
        all_fx = dict(grain_active=True, halation_active=True, overscan_active=True)
        assert np.array_equal(image(**all_fx), image(**all_fx, striped=True, strip_rows=32))
    print("PASS: default, neutral pixels, independent effects, restored look, export path")


if __name__ == "__main__":
    main()
