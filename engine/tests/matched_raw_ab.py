#!/usr/bin/env python3
"""Compare two matched native Metal renders; see the macOS VALIDATION guide."""
import argparse
import hashlib
import json
import math
import platform
import re
import secrets
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

import numpy as np

from spk_ctypes import ENGINE, Engine, EngineError

ROOT = ENGINE.parent
DECODER = ROOT / "rfc/probes/rfc023-decode-raw.swift"
LAYOUT = "RGB float32 LE, packed, top row first"


def sha_file(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def sha_pixels(pixels, dtype):
    ordered = np.ascontiguousarray(pixels, dtype=dtype)
    return hashlib.sha256(memoryview(ordered).cast("B")).hexdigest()


def read_rgb(path, width, height, long_edge):
    if not (0 < width <= long_edge and 0 < height <= long_edge):
        raise ValueError("RAW decoder returned invalid dimensions")
    if path.stat().st_size != width * height * 3 * 4:
        raise ValueError("RAW pixel bytes do not match the reported dimensions/format")
    rgb = np.fromfile(path, "<f4").reshape(height, width, 3)
    if not np.isfinite(rgb).all() or not np.any(rgb):
        raise ValueError("RAW decode returned non-finite or all-zero pixels; check Core Image access")
    return rgb


def decode(raw, expected_hash, long_edge, scratch):
    if sha_file(raw) != expected_hash:
        raise ValueError("RAW SHA-256 does not match --raw-sha256")
    exe, f32 = scratch / "decode", scratch / "linear.rgb"
    subprocess.run(
        ["xcrun", "swiftc", "-O", "-module-cache-path", str(scratch / "modules"),
         str(DECODER), "-o", str(exe)],
        check=True,
    )
    result = subprocess.run(
        [str(exe), str(raw), str(f32), str(long_edge), "--matched"],
        capture_output=True, text=True,
    )
    if result.returncode:
        raise ValueError(result.stderr.strip() or "Core Image RAW decode failed")
    info = json.loads(result.stdout)
    if (info["format"] != LAYOUT or info["color_space"] != "linear ProPhoto RGB"
            or info["white_balance"]["mode"] != "as-shot" or info["sharpness"] not in (None, 0)):
        raise ValueError("RAW decode did not honor the matched input contract")
    rgb = read_rgb(f32, info["width"], info["height"], long_edge)
    if sha_file(raw) != expected_hash:
        raise ValueError("RAW changed while it was being decoded")
    return rgb, {"kind": "camera RAW", "original_sha256": expected_hash, **info}


def synthetic():
    yy, xx = np.mgrid[0:1:64j, 0:1:96j].astype(np.float32)
    rgb = np.stack((0.012 + xx * 0.75, 0.025 + yy * 0.54, 0.038 + (1 - xx) * yy * 0.63), axis=2)
    return rgb, {
        "kind": "synthetic wiring check (not RAW)", "width": 96, "height": 64,
        "format": LAYOUT, "color_space": "linear ProPhoto RGB", "white_balance": None,
    }


def fingerprints(library, resources):
    if not library.is_file() or not (resources / "spektrafilm.metallib").is_file():
        raise ValueError("each engine needs a built dylib and its matching Metal resource directory")
    common = {}
    for p in sorted(resources.rglob("*")):
        name = p.relative_to(resources).as_posix()
        if p.is_symlink():
            raise ValueError(f"resource symlinks are not supported: {name}")
        if p.is_file() and name != "spektrafilm.metallib":
            common[name] = sha_file(p)
    if not common:
        raise ValueError("missing non-shader engine resources")
    digest = hashlib.sha256(json.dumps(common, sort_keys=True).encode("utf-8")).hexdigest()
    return {
        "dylib_sha256": sha_file(library),
        "metallib_sha256": sha_file(resources / "spektrafilm.metallib"),
        "non_shader_resources_sha256": digest,
    }


def stock_type(resources, stock, seen=None):
    if not re.fullmatch(r"[a-zA-Z0-9_]+", stock):
        raise ValueError("film stock must be a profile ID")
    seen = set() if seen is None else seen
    if stock in seen:
        raise ValueError("film profile inheritance cycle")
    seen.add(stock)
    data = json.loads((resources / "profiles" / (stock + ".json")).read_text())
    info = data["info"]
    if "type" not in info and "derived_from" in data:
        return stock_type(resources, data["derived_from"], seen)
    if info.get("stage") != "filming" or info.get("type") not in ("negative", "positive"):
        raise ValueError("film stock must be a negative or positive filming profile")
    return info["type"]


def recipe_for(args):
    # No individual A/B adjustments. Exposure is applied once to the shared raster.
    return dict(
        product_defaults=True, auto_exposure=False,
        camera_prep_exposure_ev=0, basic_exposure_ev=0, exposure_compensation_ev=0, film_match_ev=0,
        input_color_space="ProPhoto RGB", input_cctf_decoding=False,
        output_color_space=args.output_space, output_cctf_encoding=True, extended_dynamic_range=False,
        film_format_mm=36, film_colour_active=True, film_strength=100, film_concentration=100,
        film_stock=args.film, print_stock=args.paper,
        digital_scan=args.route == "digital", scan_film=args.route == "direct",
        digital_intermediate=False, scene_latitude_active=False, scene_latitude_b_active=False,
        scan_exposure_ev=0, scan_contrast=0, scan_softness=0, scan_warmth=0, scan_tint=0,
        grain_active=False, glare_active=False, halation_active=not args.no_halation,
        scanner_sharpening_amount=0, overscan_active=False, date_imprint_active=False,
        striped=False,
    )


def differences(a, b):
    if (a.dtype != np.uint16 or b.dtype != np.uint16 or a.shape != b.shape
            or a.ndim != 3 or a.shape[2] != 4 or not a.size):
        raise ValueError("pixel parity requires matching nonempty uint16 RGBA arrays")
    if np.array_equal(a, b):
        changed, peak = 0, 0
    else:
        delta = np.abs(a.astype(np.int32) - b)
        changed, peak = int(np.count_nonzero(np.any(delta, axis=2))), int(delta.max())
    return {"exact": not changed, "changed_pixels": changed, "total_pixels": a.shape[0] * a.shape[1],
            "max_channel_delta_16bit": peak}


def render_pair_member(library, resources, source, recipe):
    with Engine(library, resources) as engine:
        caps = engine.capabilities()
        backend = caps["backend"]
        if not backend["gpu_available"] or backend["render_core"] != "native-metal":
            raise ValueError("native Metal renderer not available")
        if "safe" not in backend["math_mode"]:
            raise ValueError("native Metal math guard is not safe")
        resolved = None
        first = None
        for _ in range(2):
            with engine.open(source, recipe) as session:
                params = session.get_params()
                mismatch = [k for k, v in recipe.items()
                            if k != "product_defaults" and params.get(k) != v]
                if mismatch:
                    raise ValueError("engine did not honor: " + ", ".join(mismatch))
                pixels, _ = session.render("full")
            if pixels.shape != (*source.shape[:2], 4):
                raise ValueError("render changed the matched raster dimensions")
            if not np.any(pixels[..., :3]):
                raise ValueError("render returned all-zero RGB; check Metal access or the exposure")
            if first is None:
                first, resolved = pixels, params
            elif resolved != params or not differences(first, pixels)["exact"]:
                raise ValueError("same-engine repeat differed; pixel parity would be inconclusive")
    return first, {"device": backend["gpu"], "math_mode": backend["math_mode"],
                   "version": caps["version"], "resolved_recipe": resolved, "repeat_exact": True}


def check_inputs(args, parser):
    if not math.isfinite(args.ev) or not -6 <= args.ev <= 6:
        parser.error("--ev must be between -6 and +6")
    if not 64 <= args.long_edge <= 4096:
        parser.error("--long-edge must be between 64 and 4096")
    if args.raw and (not args.raw_sha256 or len(args.raw_sha256) != 64
                     or any(c not in "0123456789abcdef" for c in args.raw_sha256)):
        parser.error("--raw needs a lowercase --raw-sha256 from the source manifest")
    if args.synthetic and args.raw_sha256:
        parser.error("--raw-sha256 needs --raw")
    if args.blind and not args.previews:
        parser.error("--blind needs --previews")
    if args.previews and args.output_space != "sRGB":
        parser.error("--previews requires sRGB output")
    if not re.fullmatch(r"[a-zA-Z0-9_]+", args.paper):
        parser.error("--paper must be a profile ID")
    out = args.output.resolve()
    if out.is_relative_to(ROOT):
        parser.error("--output must be outside the checkout")
    if out.exists():
        parser.error("--output must be a new directory")
    return out


def write_png(path, pixels):
    # sRGB color-encoded 8-bit RGB preview. Equality uses RGBA16 before this conversion.
    rgb = ((pixels[..., :3].astype(np.uint32) + 128) // 257).astype(np.uint8)
    height, width, _ = rgb.shape

    def chunk(tag, data):
        crc = zlib.crc32(tag + data)
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    rows = b"".join(b"\0" + row.tobytes() for row in rgb)
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"sRGB", b"\0") + chunk(b"IDAT", zlib.compress(rows))
        + chunk(b"IEND", b"")
    )


def run(args, out):
    pairs = tuple(tuple(Path(p).resolve() for p in pair) for pair in (args.engine_a, args.engine_b))
    identities = [fingerprints(*pair) for pair in pairs]
    if identities[0]["non_shader_resources_sha256"] != identities[1]["non_shader_resources_sha256"]:
        raise ValueError("non-shader resources differ; stage the same baseline resources for each engine")
    polarity = stock_type(pairs[0][1], args.film)
    if args.route != "direct" and polarity == "positive":
        raise ValueError("reversal stock requires --route direct; it is not a digital positive conversion")
    with tempfile.TemporaryDirectory(prefix="silverphase-matched-raw-") as tmp:
        if args.raw:
            src, decode_info = decode(args.raw, args.raw_sha256, args.long_edge, Path(tmp))
        else:
            src, decode_info = synthetic()
        input_hash = sha_pixels(src, "<f4")
        shared = np.ascontiguousarray(src * np.float32(2 ** args.ev), dtype=np.float32)
        shared.setflags(write=False)
        shared_hash = sha_pixels(shared, "<f4")
        recipe = recipe_for(args)
        renders = []
        for pair, info in zip(pairs, identities):
            rgba, meta = render_pair_member(*pair, shared, recipe)
            if sha_pixels(shared, "<f4") != shared_hash:
                raise ValueError("render changed the supposedly shared input")
            if fingerprints(*pair) != info:
                raise ValueError("engine files changed during rendering")
            info.update(meta, rgba16_sha256=sha_pixels(rgba, "<u2"))
            renders.append(rgba)
    delta = differences(*renders)
    matches = {"any": True, "exact": delta["exact"], "different": not delta["exact"]}[args.expect]
    report = {
        "host": platform.platform(), "tier": "full", "route": args.route, "stock_type": polarity,
        "output_color_space": args.output_space,
        "source": decode_info, "decoded_rgb_sha256": input_hash,
        "shared_exposure_ev": args.ev, "shared_engine_rgb_sha256": shared_hash,
        "meter": "off", "requested_recipe": recipe,
        "resolved_recipes_exact": identities[0]["resolved_recipe"] == identities[1]["resolved_recipe"],
        "engines": dict(zip(("engine_a", "engine_b"), identities)),
        "pixels": delta, "expect": args.expect, "expect_met": matches,
    }
    out.mkdir(mode=0o700)
    if args.previews:
        order = (0, 1) if not args.blind or secrets.randbelow(2) == 0 else (1, 0)
        files = out / "previews"
        files.mkdir()
        report["previews"] = {}
        for k, index in zip(("A", "B"), order):
            path = files / (k + ".png")
            write_png(path, renders[index])
            report["previews"][k] = {"engine": ("engine_a", "engine_b")[index],
                                     "file_sha256": sha_file(path)}
    (out / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(f"{delta['changed_pixels']:,}/{delta['total_pixels']:,} pixels changed; "
          f"max RGBA16 channel delta {delta['max_channel_delta_16bit']}; {out / 'report.json'}")
    if not report["resolved_recipes_exact"]:
        print("Resolved recipes differ; inspect report.json before attributing any pixel differences.")
    if not matches:
        print(f"Pixel expectation failed: expected {args.expect}")
    return 0 if matches else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--raw", type=Path, help="local camera RAW you are authorized to use")
    source.add_argument("--synthetic", action="store_true", help="96x64 native harness smoke test, not RAW")
    parser.add_argument("--raw-sha256")
    parser.add_argument("--engine-a", nargs=2, required=True, metavar=("DYLIB", "RESOURCES"))
    parser.add_argument("--engine-b", nargs=2, required=True, metavar=("DYLIB", "RESOURCES"))
    parser.add_argument("--output", type=Path, required=True, help="new output directory outside this checkout")
    parser.add_argument("--route", choices=("digital", "direct", "optical"), required=True)
    parser.add_argument("--film", default="kodak_portra_400")
    parser.add_argument("--paper", default="kodak_supra_endura")
    parser.add_argument("--ev", type=float, default=0, help="shared EV applied once to the decoded linear RGB")
    parser.add_argument("--long-edge", type=int, default=1600, help="RAW decode cap, no upscaling (64-4096)")
    parser.add_argument("--expect", choices=("any", "exact", "different"), default="any")
    parser.add_argument("--no-halation", action="store_true", help="disable halation equally on both sides")
    parser.add_argument("--output-space", choices=("sRGB", "ProPhoto RGB"), default="sRGB")
    parser.add_argument("--previews", action="store_true", help="opt-in to writing 8-bit sRGB images")
    parser.add_argument("--blind", action="store_true", help="randomize preview sides; keep report.json private")
    args = parser.parse_args()
    out = check_inputs(args, parser)
    try:
        return run(args, out)
    except (EngineError, OSError, subprocess.CalledProcessError, ValueError) as error:
        parser.exit(2, f"Matched RAW A/B stopped: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
