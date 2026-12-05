# Film damage experiment

> [Current Mac lab and calibration guide](FILM-DAMAGE-CALIBRATION.md). The procedural stages below are a historical research log.

This branch adds the portable marks generator and CPU reference, not a shipping control. The CPU evaluator is a test oracle, not a production fallback.

## Product behavior

- In Scan, offer **Dust** and **Scratches** (off by default), plus **Regenerate**. Do not expose an amount slider. Store the seed with the edit so reopen and undo restore the same marks. Switching either effect must not move the other.
- Treat format and emulsion separately. The Super 8, 16 mm, still 35 mm and 120 reference presets vary relative size and frequency using the pre-crop film gate plus a format-specific seed salt. Changing format gives a different layout, but preview, export and crop keep it stable. Explicit stock metadata supplies negative/reversal/silver monochrome response independently.
- Model normal still scans with short marks in physical millimetres and occasional gaps. A 36 × 24 mm reference gate limits a default scratch to 4.6 mm; some seeds have no scratch. Longer transport damage exists but is not the normal still preset. This is an artistic prototype, not measured stock data or a match to Dehancer assets.
- Keep the marks inside the image gate, not on the simulated edge. Preserve them when Film Color is disabled. Do not add them to the unedited comparison image or the negative/DI outputs.

[Dehancer’s published method](https://www.dehancer.com/learn/articles/dehancer-film-damage) combines real-film samples with generation and transformations and uses 8/16/35/65 mm profiles. Our 120 preset is not its 65 mm profile and this experiment is procedural only. [Kodak’s handling guide](https://www.kodak.com/en/motion/page/handling-of-processed-film/) describes the equipment damage that can cause continuous longitudinal scratches.

## Rendering contract

Use the upright image's **pre-crop** film coordinates. Crop exposes a window into that gate; it does not get a new layout. Pass the dimensions of the image area within the **actual target raster**, not the source dimensions, screen points, or a border-inclusive frame. Each tier rasterizes the same marks independently, averaging pixel coverage to keep subpixel traces visible. If the export writer normally resizes an already encoded raster, move damage rasterization to the final-size linear output for that route; simply enabling the effect on Full would not meet this contract.

For Metal integration, use the same inverse geometry as `node_geometry` (including fine rotation and mirrors), the picture gate and the absolute strip coordinates. Apply exactly once in linear light before the output transfer curve, on both the normal scan and color-off paths. The separate legacy edge pass must not introduce marks again. Route tests through actual final export, including resized SDR/EDR, rather than comparing only engine-tier buffers. Use compact per-tile mark lists or measure a comparable sparse strategy; do not allocate a second full-size image for the mask.

## Verification

```sh
c++ -std=c++17 -O2 -Wall -Wextra -Werror -pedantic \
    engine/tests/film_damage_geometry.cpp -o /tmp/silverphase-film-damage
/tmp/silverphase-film-damage
```

The reference checks layout, crop, quarter turns, strips, direct rasterization and isolated subpixel coverage at 1× and 4×. Pixel identity is expected for strips and same-pitch crops, not across resolutions. Fine rotation/mirrors, UI persistence, stock-catalog mapping, full Metal equivalence, output routing and device performance remain integration gates.

[简体中文](FILM-DAMAGE.zh-CN.md)

## Organic 35 mm proof (not wired)

The second CPU reference generates an irregular dust body with an offset lobe,
and short transport-axis scratches with changing width, faded ends, uneven
intensity and occasional gaps. The long-axis assumption is specific to the
still 35 mm proof. A single generated scratch spans at most 2.44 mm before
breakup; the shape seed does not perturb placement, effect isolation or stock
polarity. The legacy sampler remains available for direct comparison and is
still the default. Other formats, the app and GPU are unchanged.

MONONODES is a visual reference, not an asset source. Darkroom is an
algorithmic comparison, not vendored code. The new shape is hand tuned, not
measured or validated against real scans. The proof reuses Silverphase's
published lotus plate and needs no dust or scratch textures.

Compile the portable RGB8 preview driver with
`c++ -std=c++17 -O2 engine/tests/film_damage_preview.cpp -o /tmp/damage-preview`.
It takes width, height, seed, and `legacy` or `organic35` as arguments; pass
packed sRGB RGB8 pixels on stdin and read the same format from stdout. Use the
same 3:2 input and resolution for both styles and include an off control.

## Dust and fibres only: format and output proof

The approved small-mark 35 mm study seeds a separate offline reference.
It draws angular flakes, small specks and kinked/tapering fibres from
procedural contours; no scratch generator or photographed texture is used.
Geometry scales isotropically with the physical gate window. Super 8, 16 mm,
35 mm, 645, 6×6 and 6×7 have separate nominal dimensions and curated counts,
not measured densities. 3:2 side-by-side examples deliberately use the same
source image framing. For editing this reference uses the unchanged full
photo extent and a subsequent crop rectangle, rather than making a new layout
for the crop. Native dimensions and stock metadata must be settled before app
integration. The old C++ scratch experiment is not changed by this test.

Run from the repository root with Python, NumPy, Pillow (11+) and SciPy:

```sh
python3 engine/tests/film_dust_reference_test.py \
    docs/site/plates/lotus-vision3-500t.webp /tmp/film-dust-proof
```

The 1,600 and 4,800 outputs are independently rasterized on the same fine
sample lattice; compare area-averaged coverage, not JPEG bytes or sequential
resize output. The checks cover focused native-size mask samples, a separately
rendered crop, rotation of the completed crop and seed stability. This is CPU
geometry/SDR proof only, not a native shader, HDR, or product compatibility test.

Super 8 density was then reduced against a full-frame visual reference: keep
260 of the original 1,090 speck candidates and five of eight fibres, including
one long fibre. These are generator counts, not visible mark counts or
measurements of the reference. A separate seeded selection keeps surviving
marks at identical positions and with identical geometry/compositing. Other
formats and edge softness are unchanged. No reference pixels are used.

An optional mixed-focus experiment applies one shared optical treatment to
particles and fibres. A local focus field mixes a firmer core and a soft
shoulder, with nonuniform transmission inside the same mark. The shapes,
count, and seed do not change. The diagnostic component masks are solely for
pointing out fibres in comparisons; one Dust control would include both.
This does not activate the alternative in app or change default rendering.

The optional longitudinal fibre proof keeps a faint continuous centreline.
Nonperiodic highlight intervals on that line have independent length, strength
and fading on each side; some long threads also have short dim interruptions.
Approximately normalize integrated fibre brightness for the comparison.
Particles are bit-identical with this option on or off. The shared mixed-focus
optical pass remains the same and no separate user control is implied.

The optional firm-core study keeps the same morphology and count. It only
raises part of selected high-coverage marks toward a neutral plateau (test
maximum alpha 0.92); the translucent shoulder is retained. A separate weak
cool-rim trial changes only tint near the boundary. Neither is the default,
and neither coefficient is evidence of another product's parameters.

For a matched RGB8 **sRGB** PNG off/on pair, hold framing, output settings,
grain, and seed fixed. Use `film_dust_pair_measure.py OFF.png ON.png --rect
X0 Y0 X1 Y1` for the mark and again for nearby clean pixels. It measures
linear RGB and luminance differences, not the source alpha. The tool does
not convert profiles or align images. Do not use private pair pixels as assets.

The second core trial models a continuous optical-depth field from distance
to the particle edge and local transmission rather than pasting a flat
white centre. Its cool fringe is a separate art-directed hypothesis, not
a measured scanner model. Only some eligible marks exceed the local
sharpness threshold; select the edge facing the direction of the
image field, then suppress colour towards the core. Diffuse outlines and
the rest of the marks remain neutral. Default and previous trials are retained.
