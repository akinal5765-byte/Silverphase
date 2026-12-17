# Independent RAW holdout: warm-highlight candidate

**Research decision: keep #108 as the appearance baseline.** Seven previously
unused RAWs expose a stock-separation failure that the original two JPEG
fixtures did not. Some warm skin hues are steadier with changing exposure, but
that benefit is local and subtle. The candidate does not pass the existing
95% between-stock separation floor on this set. Neither software output is a
physical scanner or skin-color reference.

## What was tested

- Apple M1 Pro, macOS 27.3 (26C60); branch source `11d1496`; paired Metal
  targets `virtual-scan` (#108 port) and `virtual-warm-highlight-test`.
  No ordinary app or export change. The same five ProPhoto tables fitted
  before this holdout were reused, not fitted to these frames.
- [MIT–Adobe FiveK](https://data.csail.mit.edu/graphics/fivek/), Bychkovsky,
  Paris, Chan and Durand, CVPR 2011. Independently captured digital DNGs,
  selected by subject and light, **not** seven physical film scans or
  instrument-measured skin samples. Consult the dataset's research licenses.
  No original photograph, crop, or derivative is distributed here.
- Each original demosaiced once per resolution using CIRAWFilter, as-shot
  WB, disabled system sharpening if supported, no display tone boost,
  and float32 **linear ProPhoto RGB**. Native highlights, including values
  over 1, were retained. The same buffer times a single scene-linear gain
  (−1.35, 0, +1.45 EV) fed both engines. No auto-exposure, brightness fit,
  white-balance refit, or scan-exposure bracketing. This isolates the scan
  readout; it is not an end-to-end app test.
- Full-frame compositions at 672 px long edge, full render tier, five stocks,
  yielding 105 A/B pairs plus 105 same-input candidate-off controls. **105/105
  controls matched the baseline's 16-bit RGB at every pixel.**
- At each scene and exposure we compared ten distinct stock pairs, using the
  previous native test's mean Oklab (a,b) distance on the same fixed
  non-dark, non-gray pixel mask derived from the zero-EV input (not
  independently for each stock). Ratios are between the mean distances,
  not mean pixelwise ratios. A small absolute change in an already close
  pair can produce a proportionally larger relative change.

## Results

| FiveK ID | Scene | Lowest retained stock separation (672 px) | Stock-pair comparisons below 95% |
|---|---|---:|---:|
| a0002 | Indoor portrait, mixed light | 98.37% | 0 / 30 |
| a0388 | Two people by a cool window | 99.28% | 0 / 30 |
| a0462 | Group indoors at night | 97.99% | 0 / 30 |
| a0541 | Two faces, bright birthday candles | **93.32%** | **3 / 30** |
| a0549 | Night neon against blue sky | 97.86% | 0 / 30 |
| a0582 | Window-lit portrait, yellow shirt | **93.56%** | **1 / 30** |
| a0673 | Portrait against a red wall | 96.82% | 0 / 30 |

Independent re-decode at **1,344 px**, fresh sessions and reversed A/B
execution order: all four failures reproduced. The candle frame's +1.45 EV
Portra 400 / Ektar 100 separation went from 0.008907 to 0.008312 at 672 px
(93.32%), and from 0.008924 to 0.008310 at 1,344 px (93.12%). On the same
frame at zero EV, Gold / Ektar retained 94.30% and Portra / Ektar 94.66% at
1,344 px. On the window-lit portrait, Gold / Ektar at +1.45 EV retained
93.55% (0.002945 → 0.002755) at 1,344 px.

**Skin and control crops.** Regions were fixed on the decoded source rather
than selected for a favorable A/B difference. For the same stock and same
physical pixels we measured mean absolute circular Oklab hue drift between
0 and +1.45 EV, on baseline pixels chromatic and bright enough at both
exposures. Of 55 face-region/stock comparisons, 44 changed by less than
0.01°. The encouraging case was the red-wall portrait: Ektar's left cheek
region drift fell from 2.71° to 1.04° (672 px), and 2.75° to 1.08°
(1,344 px). The original region includes the bottom of an eyeglass rim;
a smaller below-rim cross-check at 1,344 px also improved (2.39° → 0.87°,
162 eligible pixels). A smaller drift does not imply a physically more
accurate skin color.

The bright window core, white numeral, cool sky and blue window control
rectangles remained exactly unchanged for all five stocks/three exposures.
The selected bright window is an image control, not a claim of measured
sensor clipping. Comparing side-by-side views did not reveal an obvious
whole-face improvement; the amplified difference views localize small
changes to parts of faces and lit object edges. Keep the prototype out of
the default renderer.

## Repeating the measurement locally

Use the seven original DNGs by ID from the source dataset (the harness checks
their SHA-256). Retain the applicable licenses with your local files. Do not
commit the images, decoded linear buffers, or renderings. Use the existing
Metal build and table-export commands in [the main study](README.md).
`check_raw_holdout.py` consumes only DNGs and already-developed buffers:
`<stem>.rgb` is row-major little-endian float32 RGB; `<stem>.txt` begins
with width and height. Keep scene orientation identical. The script writes
only numeric metrics, hashes, and fixed region coordinates.

On macOS, for this test, copy `rfc/probes/rfc023-decode-raw.swift` locally and
insert `if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }` before
`filter.isDraftModeEnabled = false`. Compile with `xcrun swiftc -O` and do
not modify the Swift file in the repo. Example, assuming `decode` is the
local compiled binary:

```sh
mkdir -p "$decoded"
for p in "$inputs"/*.dng; do
  stem=$(basename "$p" .dng)
  ./decode "$p" "$decoded/$stem.rgb" 672 > "$decoded/$stem.txt"
done
python engine/tests/warm_highlight/check_raw_holdout.py \
  --inputs "$inputs" --decoded "$decoded" --tables "$tables" --output "$new_results"
```

The expected outcome on this build is a **nonzero exit with four comparisons
below 95%**, after writing the measurements, not a passing acceptance check.
Processing the whole image with locked development is intentional; reconstructing
from an embedded JPEG, clamping prefilm RGB to 0–1, or selecting a fresh
auto-exposure per variant is not a substitute.
