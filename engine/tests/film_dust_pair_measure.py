"""Inspect a registered on/off sRGB RGB8 PNG pair, not an opacity estimator."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image


def read_srgb_png(path):
    with Image.open(path) as image:
        if image.format != "PNG" or image.mode != "RGB":
            raise ValueError("expected an RGB8 PNG (sRGB)")
        x = np.asarray(image, dtype=np.float32) / 255.
    return np.where(x <= .04045, x / 12.92, ((x + .055) / 1.055)**2.4)


def measure(off, on, rectangle):
    if off.shape != on.shape:
        raise ValueError("input images must be the same pixel dimensions")
    x0, y0, x1, y1 = rectangle
    h, w = off.shape[:2]
    if not (0 <= x0 < x1 <= w and 0 <= y0 < y1 <= h):
        raise ValueError("measurement rectangle must lie inside the image")
    rgb = on[y0:y1,x0:x1] - off[y0:y1,x0:x1]
    y = rgb @ np.array([.2126,.7152,.0722], dtype=np.float32)
    peak = np.unravel_index(np.abs(y).argmax(), y.shape)
    return {
        "rect": list(rectangle),
        "peak_absolute_delta_Y_xy": [x0+int(peak[1]),y0+int(peak[0])],
        "peak_delta_RGB": [float(v) for v in rgb[peak]],
        "peak_delta_Y": float(y[peak]),
        "median_absolute_RGB": [float(v) for v in np.median(np.abs(rgb),axis=(0,1))],
        "delta_B_minus_R_range": [float(fn(rgb[...,2]-rgb[...,0])) for fn in (np.min,np.max)],
    }


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("off", type=Path)
    p.add_argument("on", type=Path)
    p.add_argument("--rect", type=int, nargs=4, action="append", required=True,
                   metavar=("X0","Y0","X1","Y1"), help="repeat for a mark and a nearby clean control")
    a=p.parse_args()
    off,on=read_srgb_png(a.off),read_srgb_png(a.on)
    print(json.dumps([measure(off,on,r) for r in a.rect],indent=2))


if __name__ == "__main__":
    main()
