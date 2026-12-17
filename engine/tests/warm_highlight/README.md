# Virtual positive: localized warm-highlight research

**Draft / research only.** This is not a change to the shipped Digital Scan,
a scanner profile, a test of a physical negative, or a reason to replace the
ordinary appearance. The comparison is between two software readouts of the
same virtual negative model. The two acquired digital photographs are visual
stress cases, not calibration data or scanner reference targets.

## Why this slice

The warm drift is partly present *before* the display shoulder. Simply
changing the shoulder can help one negative but can hurt others. A broader
density-to-chroma grid also reduced the weakest sibling-film distinction to
84.9% and cost roughly 20% on the cached native path. Neither candidate is
used here.

For a narrowly supported warm highlight, infer a family of scene values from
that stock's virtual CMY observations. The iterative test-only solver reevaluates
an independent forward projection; multiple initializations, Jacobian
conditioning and a signed ±0.001 density perturbation reject ambiguous values.
Derive only a hue direction from **the same stock's** neutral-exposure readout
of the recovered ratio, not the source RGB as the rendered target. Bound the
move, preserve the pre-shoulder luminance, and ask if the moved chroma explains
the observed density better when reprojected with one fitted exposure.
Do not neutralize the stock or the light. A clipped or ill-conditioned value
has no defensible correction.

The executable approximation is a 27 × 21 × 21 two-component lookup in a
neutral-referenced dye space. Its training excludes the holdout images and all
holdout samples. It rejects low-confidence neighborhoods and samples seven
interior locations per potentially active cell before trimming the support.
This empirical interior screen is not a mathematical guarantee for every
point. It removed 16 cells / 25 support knots across five stocks. A separate
holdout then checks actual interpolation on new trajectories. The shader
applies the result before user balance/contrast and the existing shoulder.
It adds no second image pass, changes no intermediate or export precision,
and stores only one 128,088-byte float32 table per eligible stock/session.

The earlier #108 reader and #110 probe are pinned research dependencies, not
product changes. Main baseline is `d204b5c8`; original #108 appearance
reference is `50fc1ccb`; the probe is brought forward from #110 `a6f75359`.
The predecessor replication on the M1 Pro found 84/84 whole-image pairs
identical for ordinary main versus Lab 16 and 84/84 identical for the #108
port versus original #108, plus 40 comparison paths across both references.
Eight independently checked stale-Cineon/direct combinations intentionally
differ with main's merged effective-route/strength handling; this is not
color drift. Current main does not contain the #108 model.

## Observed controls (M1 Pro)

- Independent synthetic set: 54,295 sample/stock pairs; 5,275 affected cases
  independently re-inverted with perturbations, none unreliable by the tested
  screen. There were 1,035 input colors outside linear-sRGB support, none
  changed. Worst density residual increase on any measured affected
  synthetic/photo sample was below 0.00027 D (0.0005 D limit).
- Mean reprojection residual fell only in the **affected synthetic region**:
  Portra 400 3.6%, Gold 200 5.0%, Pro 400H 7.6%, Ektar 100 12.5%, Vision3 500T
  8.6%. These percentages are not whole-image scores or scanner-accuracy measures. The measured warm/cool split of equal-luminance synthetic
  surfaces retained at least 97.3% of the #108 split.
- Native Metal: two whole held-out frames (below) × five stocks × {-1.35, 0,
  +1.45} EV. Across 60 stock-pair comparisons on the same frames and exposure,
  the least stock separation retained was 96.6%, measured as mean pairwise
  Oklab chroma-vector distance on non-dark/non-achromatic reference pixels.
  Cool/neutral controls and 10,585 wide-gamut native ladder samples were
  pixel-exact; no new luminance reversal appeared. The existing nonlinear
  shoulder can change final colored Y by up to 0.00306 (linear) on those
  ladders, despite the correction's fixed *pre-shoulder* Y.
- Frame comparison: most differences are small and localized to warm
  mid-highlight regions, with no visible wholesale shift on the held-out
  three-skin-tone image. The strongest saturated highlight should remain
  untouched where hue recovery is ambiguous. None of these images establishes
  physical hue accuracy.
- On warm cached native reprints at 2560 × 1706, ABBA, 16 samples per side,
  p50 (apply controls + Metal + native readback) was 11.88 → 12.34 ms on the
  mixed scene and 12.11 → 13.59 ms on a full-frame warm pressure case. The
  latter is about +12.2%; no claim about Apple mobile devices, RAW decode,
  cold startup, end-to-end App UI, or export time is made.
- Research switch absent: 30/30 whole #108 images pixel-exact. Another 26
  bypass pairs (optical, Cineon, direct incl. stale Cineon, reversal, B&W,
  specialty, zero render strength, nonstandard processing) were exact. The
  ordinary shipping metallib rebuilt byte-identical to the same main snapshot.
  A further targeted check verified three ordinary render paths against main,
  ProPhoto-only/sRGB routing, stripe/full equivalence at matching resolutions,
  five cached adjustments that restored the exact original pixels, and
  deterministic grain and halation at a fixed recipe on the prototype.

## Local reproduction

On a Mac with Xcode/Metal and a Python 3.10+ environment with NumPy, SciPy and
Pillow, from the repo root:

```sh
engine/build.sh virtual-scan
engine/build.sh virtual-negative-probe
engine/build.sh virtual-warm-highlight-test

# Optional: engine/build.sh dylib, then pass the independently built
# d204b5c8 dylib/resources directory as --ordinary to check byte/pixel parity.
work=$(mktemp -d)
python engine/tests/warm_highlight/fit_tables.py --output "$work/fit"
python engine/tests/warm_highlight/export_tables.py "$work/fit" "$work/tables"
python engine/tests/warm_highlight/check_metal.py --tables "$work/tables" --output "$work/native"
```

For the same two new holdout photographs, save the exact credited image files
as `trio.jpg` and `lava.jpg` in a local folder and pass that directory as
`--fixtures` to **both** `fit_tables.py` and `check_metal.py`. The fitter reads
them only after fitting a completed stock table. The SHA-256 of each input is
checked. Do not place photographs, fitted tables or local results in Git.

- `trio.jpg`: [NASA / ISS Expedition 67, iss067e379039](https://www.nasa.gov/image-article/astronauts-jessica-watkins-bob-hines-frank-rubio/).
  [Image](https://www.nasa.gov/wp-content/uploads/2023/03/iss067e379039.jpg);
  `f0c5baad7a93e6a6ee483c83cf79aac061d3734323c28788d47bacdb3a484c55`.
- `lava.jpg`: [USGS / M. Patrick, Hawaiian Volcano Observatory](https://www.usgs.gov/media/images/night-view-kilauea-volcanos-summit-lava-lake-april-24-2018).
  [Image](https://d9-wret.s3.us-west-2.amazonaws.com/assets/palladium/production/s3fs-public/thumbnails/image/image1-1362.jpg);
  `d463f559a6687ed38893054279956ac5429d2f9a68178ce06188bcb1925318c4`.

This research kernel is built under its own name and never staged into application
bundles. Only this research binary and an explicit local table directory can
activate it. Eligibility is ordinary color-negative #108 digital positive
with ProPhoto RGB input, a profiled stock, standard DIR and gamma, and no camera
filter. Other cases go back to the previously compared reader. No menu, settings,
recipe or format metadata changes.

**Recommendation:** retain #108 as the standard comparison. Keep this
correction as research pending additional independent photo/RAW and wider
profile checks. The residual reduction supports correcting this particular
well-observed region, not treating all output as physically validated or
adding scanner color at this stage.

[Independent RAW holdout](RAW-HOLDOUT.md): four of 210 between-stock
comparisons fell below the 95% floor on two of seven new DNGs. Keep #108 as
the appearance baseline; do not generalize the two-JPEG retention floor.
The follow-up in the same report tests a separately built weakest-channel
floor on six additional RAWs. It preserves the stock-distance floor there
but does not establish a visible skin-color benefit; no product change.
