#!/usr/bin/env python3
"""Evaluate negative readout, grouped correction or a held-out colour comparison.

Standalone NumPy research checks. No rendering, network, calibration assets or
product defaults. See the README alongside this file for the three input schemas.
"""

import argparse
import json
from pathlib import Path

import numpy as np


def matrix(obj, name, cols=None):
    data = np.asarray(obj, dtype=np.float64)
    if data.ndim != 2 or min(data.shape) < 1 or not np.isfinite(data).all():
        raise ValueError(f"{name}: expected a nonempty finite matrix")
    if cols is not None and data.shape[1] != cols:
        raise ValueError(f"{name}: expected {cols} columns")
    return data


def readout(payload):
    """Lab 17: light sums before logs; normalization is against the same bare base."""
    base = np.asarray(payload["base"], dtype=np.float64)
    dye = matrix(payload["dye"], "dye", 3)  # wavelength × layer
    response = matrix(payload["response"], "response", len(dye))  # channel × wavelength
    layers = matrix(payload["layers"], "layers", 3)
    if base.shape != (len(dye),) or not np.isfinite(base).all():
        raise ValueError("base must have a finite density for every wavelength")
    if (response < 0).any() or not (response > 0).any(axis=1).all():
        raise ValueError("each response must have positive support and no negative weights")
    # A log-sum-exp preserves small transmittances instead of silently clipping density.
    log_w = np.full_like(response, -np.inf)
    np.log(response, out=log_w, where=response > 0)
    log_w -= np.log(10.) * base
    log_w -= np.logaddexp.reduce(log_w, axis=1)[:, None]
    residual = (layers @ dye.T) * np.log(10.)
    density = np.column_stack([-np.logaddexp.reduce(w - residual, axis=1) / np.log(10.)
                               for w in log_w])
    if not np.isfinite(density).all():
        raise ValueError("non-finite result: check input density scale")
    return {"relative_density": density.tolist()}


def text_id(row, key):
    value = row[key]
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{key} must be a nonempty string")
    return value


def records(payload):
    rows = payload["frames"]
    if not isinstance(rows, list) or not rows:
        raise ValueError("frames must be a nonempty list")
    names = [text_id(r, "id") for r in rows]
    if len(names) != len(set(names)):
        raise ValueError("duplicate frame id")
    return rows


def pool(rows):
    votes = np.asarray([r["move"] for r in rows], dtype=np.float64)
    # One vote per eligible frame, not per pixel. Density is a separate estimate.
    ok = np.array([r["n"] >= 64 for r in rows])
    color = np.median(votes[ok, :2], axis=0) if ok.any() else [0., 0.]
    return {"frames": len(rows), "colour_votes": int(ok.sum()),
            "move": [*map(float, color), float(np.median(votes[:, 2]))]}


def scope(payload):
    """Lab 18: compare per-frame proposals against roll and lighting-group medians."""
    rolls, groups = {}, {}
    for row in records(payload):
        roll, group = (text_id(row, k) for k in ("roll", "group"))
        n = row["n"]
        if type(n) is not int or n < 0:
            raise ValueError("n must be the nonnegative count of eligible samples")
        move = np.asarray(row["move"], dtype=np.float64)
        if move.shape != (3,) or not np.isfinite(move).all():
            raise ValueError("move must contain finite warmth, tint and exposure")
        rolls.setdefault(roll, []).append(row)
        groups.setdefault(roll, {}).setdefault(group, []).append(row)
    return {k: {"roll": pool(rows), "groups": {g: pool(rs) for g, rs in groups[k].items()}}
            for k, rows in rolls.items()}


def design(n, kind):
    # Lab 19: one-sided input; never use the target or its midpoint at prediction time.
    light, a, b = n.T
    t = (light - 55.) / 36.
    c = np.maximum(10., np.hypot(a, b))
    u, v = a / c, b / c
    one = np.ones_like(t)
    if kind == "matrix":
        return np.column_stack((one, u, v))
    terms = [one, t, t*t, t*t*t]
    if kind in ("interaction", "quadratic"):
        terms += [u, v, t*u, t*v]
    if kind == "quadratic":
        terms += [u*u, u*v, v*v, t*t*u, t*t*v]
    return np.column_stack(terms)


def holdout(payload):
    """Predict a frame's target a,b with its entire processing source left out."""
    frames = []
    for row in records(payload):
        n, f = (matrix(row[k], k, 3) for k in ("n", "f"))
        h = np.asarray(row["hold"])
        if f.shape != n.shape or h.dtype != np.bool_ or h.shape != (len(n),) or not h.any():
            raise ValueError("paired arrays and nonempty boolean check mask must match")
        frames.append((row["id"], text_id(row, "source"), n, f[:, 1:] - n[:, 1:], h))
    sources = sorted({frame[1] for frame in frames})
    if len(sources) < 2:
        raise ValueError("leave-one-source-out needs at least two independent sources")

    kinds = ("matrix", "tone", "interaction", "quadratic")
    # Accumulate equal-weight frame moments per source, then give each training
    # source equal weight regardless of frame count or number of sampled regions.
    scores = {name: {} for name, *_ in frames}
    for kind in kinds:
        moments = {}
        for source in sources:
            by_frame = []
            for _, s, n, target, _ in frames:
                if s == source:
                    x = design(n, kind)
                    by_frame.append((x.T @ x / len(n), x.T @ target / len(n)))
            moments[source] = tuple(np.mean(values, axis=0) for values in zip(*by_frame))
        for source in sources:
            other = [value for s, value in moments.items() if s != source]
            gram, rhs = (np.mean(values, axis=0) for values in zip(*other))
            coef = np.linalg.solve(gram + np.eye(len(gram)) * .004, rhs)
            for name, s, n, target, h in frames:
                if s != source:
                    continue
                baseline = np.linalg.norm(target[h], axis=1).mean()
                error = np.linalg.norm(target[h] - design(n[h], kind) @ coef, axis=1).mean()
                scores[name].update(identity=float(baseline), **{kind: float(error)})
    medians = {k: float(np.median([score[k] for score in scores.values()]))
               for k in ("identity", *kinds)}
    return {"frames": scores, "median_frame_mean_ab_error": medians}


CHECKS = {"readout": readout, "scope": scope, "holdout": holdout}


def oklab_srgb16(rgb):
    rgb = rgb[..., :3].astype(np.float64) / 65535
    lin = np.where(rgb <= .04045, rgb / 12.92, ((rgb + .055) / 1.055) ** 2.4)
    lms = lin @ np.array([[.4122214708, .2119034982, .0883024619],
                          [.5363325363, .6806995451, .2817188376],
                          [.0514459929, .1073969566, .6299787005]])
    return (100 * np.cbrt(lms)) @ np.array([[.2104542553, 1.9779984951, .0259040371],
                                             [.7936177850, -2.4285922050, .7827717662],
                                             [-.0040720468, .4505937099, -.8086757660]])


def compare_pixels(a, b, stride):
    if a.shape != b.shape or a.ndim != 3 or min(a.shape) < 1 or a.shape[2] not in (3, 4):
        raise ValueError("expected equal nonempty H × W × RGB(A) arrays")
    if any(x.dtype.kind != "u" or x.dtype.itemsize != 2 for x in (a, b)):
        raise ValueError("expected 16-bit unsigned encoded sRGB")
    if stride < 1:
        raise ValueError("stride must be positive")
    if a.shape[-1] == 4 and any(np.min(x[..., 3]) != 65535 for x in (a, b)):
        raise ValueError("composite transparency before comparing")
    # Work in bands; keep one scalar per sampled pixel for an exact sample P95.
    a, b = a[::stride, ::stride], b[::stride, ::stride]
    n = a.shape[0] * a.shape[1]
    d = np.empty(a.shape[:2])
    sum_l = sum_ab = 0.
    rows = max(1, 65536 // a.shape[1])
    for i in range(0, a.shape[0], rows):
        band = slice(i, i + rows)
        delta = oklab_srgb16(b[band]) - oklab_srgb16(a[band])
        d[band] = np.linalg.norm(delta, axis=-1)
        sum_l += np.abs(delta[..., 0]).sum()
        sum_ab += np.linalg.norm(delta[..., 1:], axis=-1).sum()
    return {"samples": n, "stride": stride, "mean_ok": float(d.mean()),
            "p95_ok": float(np.percentile(d, 95)), "mean_abs_L": float(sum_l / n),
            "mean_ab": float(sum_ab / n)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="check", required=True)
    sub.add_parser("demo", help="run all three JSON checks on the tiny synthetic fixture")
    for name in CHECKS:
        sub.add_parser(name, help=CHECKS[name].__doc__).add_argument("input", type=Path)
    compare = sub.add_parser("compare-srgb16", help="descriptive difference on matched opaque sRGB arrays")
    compare.add_argument("reference", type=Path)
    compare.add_argument("candidate", type=Path)
    compare.add_argument("--stride", type=int, default=4)
    a = p.parse_args()
    try:
        if a.check == "demo":
            data = json.loads(Path(__file__).with_name("synthetic.json").read_text())
            result = {name: run(data[name]) for name, run in CHECKS.items()}
        elif a.check == "compare-srgb16":
            inputs = [np.load(path, mmap_mode="r", allow_pickle=False)
                      for path in (a.reference, a.candidate)]
            if not all(isinstance(x, np.ndarray) for x in inputs):
                raise ValueError("expected .npy arrays, not archives")
            result = compare_pixels(*inputs, a.stride)
        else:
            result = CHECKS[a.check](json.loads(a.input.read_text()))
        print(json.dumps(result, indent=2, allow_nan=False))
    except (KeyError, TypeError, ValueError, OSError, np.linalg.LinAlgError) as exc:
        p.exit(2, f"Invalid study input: {exc}\n")


if __name__ == "__main__":
    main()
