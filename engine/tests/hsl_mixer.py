"""Real Metal mixer checks. Run after engine/build.sh dylib and bundle."""
import numpy as np

from digital_scan import Engine, settings
from spk_ctypes import EngineError


def check_hue_order(engine, options, bands):
    # An sRGB colour wheel at moderate chroma stays inside ProPhoto through
    # all edits. Measure the angle in Oklab after the native render. Use XYZ
    # and a separate white-point transform here, not the shader's fused matrix.
    from colorsys import hls_to_rgb
    wheel = np.array([hls_to_rgb(i / 720, .30, .55) for i in range(721)], np.float32)
    chart = np.tile(wheel[None, :, :], (32, 1, 1))
    romm_xyz = np.array([[.797675, .135192, .031353], [.28804, .711874, .000086],
                         [0, 0, .82521]])
    d65 = np.array([[.955577, -.023039, .063164], [-.02829, 1.009942, .021008],
                    [.012298, -.020483, 1.32991]])
    lms = np.array([[.819022, .361906, -.128874], [.032984, .929287, .036145],
                    [.048177, .26424, .633548]])
    ab = np.array([[1.9779985, -2.4285922, .4505937], [.025904, .7827718, -.8086758]])
    with engine.open(chart, options) as session:
        for direction in (-1, 1):
            session.set_params({f"hsl_{name}_hue": direction * (-1)**i * 100
                                for i, name in enumerate(bands)})
            rgba = session.render("full", reprint=True)[0]
            encoded = rgba[16, :, :3].astype(float).T / 65535
            rgb = np.where(encoded < 1/32, encoded / 16, encoded ** 1.8)
            a, b = ab @ np.cbrt(lms @ d65 @ romm_xyz @ rgb)
            steps = np.diff(np.degrees(np.unwrap(np.arctan2(b, a))))
            np.testing.assert_array_equal(rgba[16, 0], rgba[16, -1])
            assert steps.min() >= 0 and steps.max() < 4, (steps.min(), steps.max())
            assert abs(steps.sum() - 360) < .01


def check_near_neutral(engine, options, bands):
    # Equal-lightness warm/cool tints increasing from barely off gray. All
    # bands receive the same lightness request: protection must not depend on
    # landing in a lucky unedited band. Use a visibly coloured control, too.
    tints = np.array([0, .0001, -.0001, .002, -.002, .08, -.08], np.float32)
    patches = .18 + np.stack((tints, 0 * tints, -tints), axis=1)
    chart = np.tile(patches[None, :, :], (32, 1, 1))
    with engine.open(chart, options) as session:
        base = session.render("full")[0]
        for value in (-100, 100):
            session.set_params({f"hsl_{band}_lightness": value for band in bands})
            edit = session.render("full", reprint=True)[0]
            shift = np.abs(edit[16, :, :3].astype(float) - base[16, :, :3]) / 65535
            assert not shift[0].any(), "neutral gray changed"
            assert shift[1:5].max() < .002, shift
            assert shift[5:].max(axis=1).min() > .01, "both coloured controls must move"


def check_grain(engine):
    # Keep the same negative for all reprints. Only the edit should change.
    patches = np.array([[.24, .16, .13], [.32, .21, .13], [.4, .25, .14], [.45, .24, .10],
                        [.3, .14, .06], [.4, .17, .04], [.42, .31, .2]], np.float32)
    chart = np.repeat(np.repeat(patches[None, :, :], 150, axis=1), 127, axis=0)
    options = settings | dict(film_colour_active=True, digital_scan=True, grain_active=True,
                              grain_sublayers_active=True, film_format_mm=4, grain_softness=.65,
                              input_color_space="ProPhoto RGB", output_color_space="ProPhoto RGB")
    with engine.open(chart, options) as session:
        base = session.render("full")[0]
        grain = np.diff(base[:, 20:130, :3].astype(float), axis=1) / 65535
        assert grain.std() > .005
        for axes in (("lightness",), ("hue", "saturation", "lightness")):
            edit = {f"hsl_orange_{axis}": 100 for axis in axes}
            session.set_params(edit)
            graded, report = session.render("full", reprint=True)
            assert report.negative_was_cached
            delta = (graded[..., :3].astype(float) - base[..., :3]) / 65535
            # Discard patch edges. Reject both a no-op and a highly speckled edit.
            inner = delta.reshape(127, len(patches), 150, 3)[:, :, 18:-18]
            assert inner.mean(axis=(0, 2, 3)).max() > .04
            assert np.diff(inner, axis=2).std(axis=(0, 2, 3)).max() < .012
        session.set_params(dict.fromkeys(edit, 0))
        np.testing.assert_array_equal(base, session.render("full", reprint=True)[0])


def check_grading(engine, options):
    """Tonal isolation on a neutral ramp, then chroma on independent colour patches."""
    zones = ("shadows", "midtones", "highlights")
    fields = {f"grade_{zone}_{axis}" for zone in zones for axis in ("hue", "saturation", "lightness")}
    fields.update(("grade_balance", "grade_blending", "grade_vibrance", "grade_saturation"))
    schema = {f["name"]: f for f in engine.params_schema()["fields"] if f["name"].startswith("grade_")}
    assert set(schema) == fields
    for key, field in schema.items():
        assert field["live"] and field["layer"] == "print" and field["default"] == 0
        bounds = [0, 360] if key.endswith("_hue") else (
            [0, 100] if key.endswith("_saturation") and key != "grade_saturation" else [-100, 100])
        assert field["range"] == bounds
    ramp = np.linspace(0, 1, 513, dtype=np.float32) ** 3
    chart = np.tile(ramp[None, :, None], (32, 1, 3))
    zero = dict.fromkeys(fields, 0)
    with engine.open(chart, options) as session:
        clean = session.render("full")[0]
        session.set_params(dict(grade_shadows_hue=220, grade_balance=55, grade_blending=100))
        np.testing.assert_array_equal(clean, session.render("full", reprint=True)[0])
        for index, zone in enumerate(zones):
            wheel = {f"grade_{zone}_hue": 220, f"grade_{zone}_saturation": 70}
            session.set_params(zero | wheel)
            result, info = session.render("full", reprint=True)
            assert info.negative_was_cached
            np.testing.assert_array_equal(result[..., 3], clean[..., 3])
            delta = result[16, :, :3].astype(int) - clean[16, :, :3].astype(int)
            samples = delta[[102, 282, 461]]
            assert np.argmax(np.max(abs(samples), axis=1)) == index, zone
            assert samples[index, 2] > samples[index, 0] + 200, zone
            for key in ("grade_balance", "grade_blending", f"grade_{zone}_lightness", f"grade_{zone}_hue"):
                session.set_params(zero | wheel | {key: 80})
                assert not np.array_equal(result, session.render("full", reprint=True)[0]), key
        for direction in (-1, 1):
            session.set_params(zero | dict(grade_shadows_lightness=100 * direction,
                                          grade_midtones_lightness=-100 * direction,
                                          grade_highlights_lightness=100 * direction, grade_blending=-100))
            grey = session.render("full", reprint=True)[0][16, :, :3].astype(int)
            assert np.diff(grey, axis=0).min() >= -2
            # The preceding pipeline can leave small channel differences even
            # for neutral input. A lightness-only edit must not introduce a
            # chromatic shift: compare the per-pixel RGB deltas to the clean
            # render, retaining the same 16-bit tolerance on their spread.
            delta = grey - clean[16, :, :3].astype(int)
            assert np.ptp(delta, axis=1).max() < 5
        session.set_params(zero)
        np.testing.assert_array_equal(clean, session.render("full", reprint=True)[0])
    patches = np.array([[.32, .19, .14], [.19, .21, .33], [.18, .18, .18]], np.float32)
    with engine.open(np.tile(patches[None, :, :], (32, 32, 1)), options) as session:
        clean = session.render("full")[0]
        session.set_params({"grade_vibrance": 80})
        vivid = session.render("full", reprint=True)[0]
        assert np.ptp(vivid[16, :2, :3].astype(int), axis=1).min() > 0
        assert np.all(np.ptp(vivid[16, :2, :3], axis=1) > np.ptp(clean[16, :2, :3], axis=1))
        session.set_params(dict(grade_saturation=-100, grade_midtones_saturation=40, hsl_blue_hue=75))
        grey = session.render("full", reprint=True)[0]
        assert np.ptp(grey[..., :3].astype(int), axis=2).max() < 5
        for tier in ("live", "preview"):
            np.testing.assert_array_equal(grey, session.render(tier)[0])
        session.set_params({"striped": True})
        np.testing.assert_array_equal(grey, session.render("full", reprint=True)[0])


def run():
    bands = "red orange yellow green aqua blue purple magenta".split()
    axes = ("hue", "saturation", "lightness")
    keys = [f"hsl_{band}_{axis}" for band in bands for axis in axes]
    # An independent sRGB chart. Its hues are not ProPhoto RGB wheel angles.
    patches = np.array([[1, 0, 0], [1, .22, 0], [1, 1, 0], [0, 1, 0],
                        [0, 1, 1], [0, 0, 1], [.42, 0, 1], [1, 0, .44],
                        [0, 0, 0], [.18, .18, .18], [1, 1, 1]], np.float32)
    chart = np.tile(patches[None, :, :] * .6, (64, 11, 1))
    options = settings | dict(output_color_space="ProPhoto RGB", film_colour_active=False,
                              extended_dynamic_range=False)
    with Engine() as engine:
        check_hue_order(engine, options, bands)
        check_near_neutral(engine, options, bands)
        check_grain(engine)
        check_grading(engine, options)
        schema = {field["name"]: field for field in engine.params_schema()["fields"]}
        assert {name for name in schema if name.startswith("hsl_")} == set(keys)
        for key in keys:
            assert schema[key]["layer"] == "print" and schema[key]["live"]
            assert schema[key]["range"] == [-100, 100] and schema[key]["default"] == 0
        with engine.open(chart, options) as session:
            clean, _ = session.render("full")
            assert all(session.get_params()[k] == 0 for k in keys)
            for i, band in enumerate(bands):
                for axis in axes:
                    key = f"hsl_{band}_{axis}"
                    session.set_params({key: 85})
                    graded, report = session.render("full", reprint=True)
                    assert report.negative_was_cached
                    diff = np.abs(graded.astype(int) - clean.astype(int))[32, :11]
                    assert diff[i].max() > 200, (key, diff)
                    assert not diff[(i + 4) % 8].any(), key
                    assert not diff[8:].any(), key
                    assert not diff[:, 3].any(), key
                    if axis == "lightness":
                        assert graded[32, i, :3].sum() > clean[32, i, :3].sum()
                    session.set_params({key: 0})
            np.testing.assert_array_equal(clean, session.render("full", reprint=True)[0])
            try:
                session.set_params({keys[0]: 101})
            except EngineError:
                pass
            else:
                raise AssertionError("out-of-range mixer edit accepted")
        edit = {f"hsl_{band}_saturation": -100 for band in bands}
        for route in ({}, {"digital_scan": True}, {"scan_film": True}):
            for strength in (0, 50, 100):
                recipe = options | route | dict(film_strength=strength, film_colour_active=strength > 0)
                with engine.open(chart, recipe) as session:
                    original = session.render("full")[0]
                    session.set_params(edit)
                    result = session.render("full", reprint=True)[0]
                    assert not np.array_equal(original, result)
                    assert np.ptp(result[32, :8, :3].astype(int), axis=1).max() < 5
                    for tier in ("live", "preview"):
                        np.testing.assert_array_equal(result, session.render(tier)[0])
                    session.set_params({"striped": True})
                    np.testing.assert_array_equal(result, session.render("full", reprint=True)[0])
        for bypass in (dict(output_color_space="sRGB"), dict(output_cctf_encoding=False),
                       dict(film_colour_active=True, digital_intermediate=True)):
            with engine.open(chart, options | bypass) as session:
                clean = session.render("full")[0]
                session.set_params(edit | dict(grade_midtones_saturation=85, grade_vibrance=-60))
                np.testing.assert_array_equal(clean, session.render("full", reprint=True)[0])
    print("HSL mixer PASS")


if __name__ == "__main__":
    run()
