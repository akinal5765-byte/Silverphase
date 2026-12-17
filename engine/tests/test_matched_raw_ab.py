"""Fast checks for the harness; no Metal, RAW fixture or reused render needed."""
import argparse
import tempfile
import unittest
from pathlib import Path

import numpy as np

from matched_raw_ab import differences, fingerprints, read_rgb, recipe_for, sha_pixels, stock_type


class MatchedRawABTests(unittest.TestCase):
    def test_parity_includes_alpha_and_counts_pixels_not_channels(self):
        a = np.zeros((2, 3, 4), dtype=np.uint16)
        b = a.copy()
        self.assertEqual(differences(a, b), {
            "exact": True, "changed_pixels": 0, "total_pixels": 6,
            "max_channel_delta_16bit": 0,
        })
        b[0, 0, 3] = 65535
        b[1, 0, :3] = [1, 2, 3]
        self.assertEqual(differences(a, b), {
            "exact": False, "changed_pixels": 2, "total_pixels": 6,
            "max_channel_delta_16bit": 65535,
        })
        self.assertNotEqual(sha_pixels(a, "<u2"), sha_pixels(b, "<u2"))
        with self.assertRaisesRegex(ValueError, "matching nonempty"):
            differences(a, b[:, :2])

    def test_truncated_and_silent_zero_decodes_fail(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "test.rgb"
            p.write_bytes(bytes(11))
            with self.assertRaisesRegex(ValueError, "bytes do not match"):
                read_rgb(p, 1, 1, 64)
            p.write_bytes(bytes(12))
            with self.assertRaisesRegex(ValueError, "all-zero"):
                read_rgb(p, 1, 1, 64)
            np.array([0.25, -0.125, 1.75], dtype="<f4").tofile(p)
            self.assertEqual(read_rgb(p, 1, 1, 64).tolist(), [[[0.25, -0.125, 1.75]]])

    def test_resource_check_distinguishes_shader_and_profile_changes(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            lib = root / "test.dylib"
            lib.write_bytes(b"dylib")
            resources = root / "resources"
            resources.mkdir()
            metal = resources / "spektrafilm.metallib"
            metal.write_bytes(b"a")
            profile = resources / "profile.json"
            profile.write_bytes(b'{"id": "a"}')
            a = fingerprints(lib, resources)
            metal.write_bytes(b"b")
            b = fingerprints(lib, resources)
            self.assertNotEqual(a["metallib_sha256"], b["metallib_sha256"])
            self.assertEqual(a["non_shader_resources_sha256"], b["non_shader_resources_sha256"])
            profile.write_bytes(b'{"id": "b"}')
            self.assertNotEqual(a["non_shader_resources_sha256"],
                                fingerprints(lib, resources)["non_shader_resources_sha256"])

    def test_routes_are_mutually_exclusive_and_do_not_meter(self):
        for route in ("digital", "direct", "optical"):
            r = recipe_for(argparse.Namespace(
                route=route, film="a", paper="b", output_space="sRGB", no_halation=False))
            self.assertEqual((r["digital_scan"], r["scan_film"], r["digital_intermediate"]),
                             (route == "digital", route == "direct", False))
            self.assertFalse(r["auto_exposure"])
            for key in ("camera_prep_exposure_ev", "basic_exposure_ev",
                        "exposure_compensation_ev", "film_match_ev", "scan_exposure_ev"):
                self.assertEqual(r[key], 0)

    def test_derived_stock_keeps_polarity(self):
        with tempfile.TemporaryDirectory() as folder:
            resources = Path(folder)
            profiles = resources / "profiles"
            profiles.mkdir()
            (profiles / "base.json").write_text('{"info": {"stage": "filming", "type": "positive"}}')
            (profiles / "derived.json").write_text('{"info": {}, "derived_from": "base"}')
            self.assertEqual(stock_type(resources, "derived"), "positive")


if __name__ == "__main__":
    unittest.main()
