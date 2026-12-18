import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import numpy as np

import validate as study


HERE = Path(__file__).resolve().parent


def fixture(name):
    return json.loads((HERE / "synthetic.json").read_text())[name]


class ReadoutTests(unittest.TestCase):
    def test_against_direct_irradiance_ratio(self):
        p = fixture("readout")
        r, base, dye, layers = (np.array(p[k]) for k in ("response", "base", "dye", "layers"))
        relative = (10. ** (-base - layers @ dye.T) @ r.T) / (10. ** -base @ r.T)
        np.testing.assert_allclose(study.readout(p)["relative_density"], -np.log10(relative),
                                   atol=1e-12, rtol=0)
        # It is NOT the weighted mean of per-wavelength densities.
        self.assertNotAlmostEqual(study.readout(p)["relative_density"][1][1], .75)

    def test_neutral_blank_gain_and_large_density(self):
        p = fixture("readout")
        p["layers"] = [[0, 0, 0], [400, 400, 400]]
        p["response"][1] = [0, 13., 13.]
        np.testing.assert_allclose(study.readout(p)["relative_density"],
                                   [[0., 0., 0.], [400., 400., 400.]], atol=1e-12)

    def test_rejects_missing_channel_support_or_bad_shape(self):
        for key, val in (("response", [[0, 0, 0]]), ("response", [[-1, 1, 1]]),
                         ("base", [1, 2]), ("dye", [[0, 2, np.nan]]), ("layers", [])):
            with self.subTest(key=key), self.assertRaises(ValueError):
                study.readout(dict(fixture("readout"), **{key: val}))


class ScopeTests(unittest.TestCase):
    def test_one_vote_per_qualified_frame(self):
        p = fixture("scope")
        p["frames"][0]["n"] = 1_000_000
        summary = study.scope(p)["R"]
        self.assertEqual(summary["roll"]["colour_votes"], 2)
        self.assertEqual(summary["roll"]["move"], [1., -.5, .1])
        self.assertEqual(summary["groups"]["day"]["move"][:2], [-6., 2.])

    def test_no_cross_roll_and_abstention_is_not_a_vote(self):
        p = fixture("scope")
        p["frames"][-1].update(roll="another", move=[30., 30., .3])
        out = study.scope(p)
        self.assertEqual(out["another"]["roll"]["move"], [0., 0., .3])
        self.assertEqual(out["another"]["roll"]["colour_votes"], 0)

    def test_invalid_vote(self):
        p = fixture("scope")
        for updates in (dict(n=-1), dict(n=True), dict(move=[1., 2.]), dict(id="f2")):
            rows = copy.deepcopy(p)
            rows["frames"][0].update(updates)
            with self.subTest(updates=updates), self.assertRaises(ValueError):
                study.scope(rows)


class HoldoutTests(unittest.TestCase):
    def test_no_adjustment_is_valid_control(self):
        medians = study.holdout(fixture("holdout"))["median_frame_mean_ab_error"]
        self.assertLess(medians["identity"], medians["interaction"])
        p = fixture("holdout")
        for r in p["frames"]:
            r["f"] = r["n"]
        self.assertEqual(set(study.holdout(p)["median_frame_mean_ab_error"].values()), {0.})

    def test_holds_out_all_frames_from_source(self):
        p = fixture("holdout")
        r = copy.deepcopy(p["frames"][0])
        r["id"] = "A2"
        p["frames"].append(r)
        before = study.holdout(p)["frames"]
        r["f"] = (np.array(r["f"]) + [0., 100., -90.]).tolist()
        after = study.holdout(p)["frames"]
        self.assertEqual(before["A1"], after["A1"])
        self.assertNotEqual(before["B1"]["interaction"], after["B1"]["interaction"])

    def test_frame_and_source_weighting(self):
        p = fixture("holdout")
        expected = study.holdout(p)["frames"]
        r = p["frames"][0]
        for k in ("n", "f", "hold"):
            r[k] *= 7
        p["frames"].append(dict(r, id="A2"))
        actual = study.holdout(p)["frames"]
        for frame in expected:
            for kind in expected[frame]:
                self.assertAlmostEqual(expected[frame][kind], actual[frame][kind], places=10)

    def test_holdout_measures_only_marked_samples(self):
        p = fixture("holdout")
        r = p["frames"][0]
        # Neither the trained coefficients nor A's test error may see this target.
        r["f"][1][2] += 30
        expected = study.holdout(fixture("holdout"))["frames"]["A1"]
        self.assertEqual(study.holdout(p)["frames"]["A1"], expected)

    def test_minimum_independent_sources_and_mask(self):
        p = fixture("holdout")
        for updates in (dict(hold=[False]*4), dict(hold=[0, 1, 0, 1]), dict(n=[[55, 0, 0]])):
            r = copy.deepcopy(p)
            r["frames"][0].update(updates)
            with self.subTest(updates=updates), self.assertRaises(ValueError):
                study.holdout(r)
        with self.assertRaises(ValueError):
            study.holdout({"frames": [p["frames"][0]]})


class PixelTests(unittest.TestCase):
    def test_gray_axis_and_partial_grid(self):
        a = np.zeros((5, 7, 3), np.uint16)
        b = a.copy()
        b[::4, ::4, :] = 65535
        result = study.compare_pixels(a, b, 4)
        self.assertEqual(result["samples"], 4)
        self.assertAlmostEqual(result["mean_ok"], 100., places=5)
        self.assertAlmostEqual(result["mean_ab"], 0., places=5)
        self.assertAlmostEqual(study.compare_pixels(a, b, 1)["mean_abs_L"], 400/35, places=5)

    def test_unusable_pixels_are_not_silently_converted(self):
        a = np.zeros((4, 5, 4), np.uint16)
        for other, stride in [(a, 1), (a[:, :2], 1), (a.astype(float), 1), (a, 0)]:
            with self.subTest(stride=stride), self.assertRaises(ValueError):
                study.compare_pixels(a, other, stride)


class CliTests(unittest.TestCase):
    def test_documented_entry_points_from_another_directory(self):
        with tempfile.TemporaryDirectory() as folder:
            run = lambda *args: subprocess.run([sys.executable, str(HERE / "validate.py"), *args],
                                                 cwd=folder, capture_output=True, text=True)
            demo = json.loads(run("demo").stdout)
            for cmd in study.CHECKS:
                path = Path(folder) / "data.json"
                path.write_text(json.dumps(fixture(cmd)))
                result = run(cmd, str(path))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout), demo[cmd])
            path = Path(folder) / "pixels.npy"
            np.save(path, np.zeros((3, 3, 3), np.uint16))
            pixel_report = json.loads(run("compare-srgb16", str(path), str(path), "--stride", "2").stdout)
            self.assertEqual((pixel_report["mean_ok"], pixel_report["samples"]), (0., 4))
            self.assertEqual(run("demo", "unexpected").returncode, 2)
            self.assertEqual(run("holdout").returncode, 2)
            path.write_text("{}")
            self.assertEqual(run("holdout", str(path)).returncode, 2)
