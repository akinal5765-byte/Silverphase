# Film Damage Lab: calibration and reproduction

[完整实扫校准记录（简体中文）](FILM-DAMAGE-CALIBRATION.zh-CN.md) · [Original research log](FILM-DAMAGE.md)

## Current scope

This is a **macOS-only experimental host path**, compiled only when the Swift and
Metal lab flags are both enabled. The App Store/GitHub release path is unchanged.
No 135 density has been accepted, and no iOS device or 61/100 MP native export is implied.

Under **Scan Rendering**, Dust & Fibres and Scratches default off. Regenerate
changes the per-edit seed. **Scan Cleanliness (Lab)** offers Clean, Standard
and More Traces for every gauge. These retain 20%, 40% and 100% of the dust
candidates, and about 40%, 70% and 100% of the fibre candidates (rounded down).
The named levels only compare the visual effect; “Standard” is not a measured
industry baseline or a default. Switching retains the surviving positions,
shapes, physical sizes and optical response. It does not affect scratches,
scan sharpness or final resolution. Existing recipes keep their former result until a level is chosen. The old
135-only choice has no separate UI. Candidate counts are not visible spot counts.

The lab uses a sparse local atlas for canvas and final-size native export. It
preserves the upright, uncropped film coordinates through crops and transforms.
A single pass composites in linear light before the output color transform.
The current gate is positive output in the native working color space, without
a rendered film edge. The original/negative/DI paths do not show the lab effect.
With no valid atlas the controls stay disabled and ordinary exports still work.

## Evidence and provenance

FILM-R's 15 paired damaged 135 frames provide scale and clustering evidence,
not a clean-film density baseline. FILM-AA's ten deliberately degraded frames
provide separate labels, not a typical count. The matched 120 glass-mount
example is a dust-removal control, not a film-only density target. Gauge-specific
caveats, scan samples, the Super 8 fibre profile and the 135 negative/reversal
contrast experiment are in the [full calibration log](FILM-DAMAGE-CALIBRATION.zh-CN.md).
Do not use adjacent video frames as independently sampled reels.

The 374-mask v0.6 library is generated, externally supplied and verified
individually by SHA-256 before packing. Neither that local archive nor any
reference scans, downloaded sample clips, extracts or private footage are
tracked. The packer only accepts the separately provided lab mask archive,
not reference scan datasets.

## Reproduce the Mac candidate

Requires Xcode with Metal, Python 3, NumPy, Pillow and SciPy. The helper builds
the project's Metal engine resources, uses an isolated lab bundle identifier,
packs the local atlas, and ad-hoc signs the result. It refuses to overwrite an
existing lab app.

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer
tools=modern_UI/Spektrafilm/Tools/film-damage
"$tools/build-lab.sh" /path/to/Silverphase-Film-Damage-Library-v0.6.zip /tmp/sp-lab-local
"$tools/self-test.sh" /tmp/sp-lab-local/atlas/atlas.json
```

The host geometry regression is intentionally separate from native acceptance:
review fit and 100% views for several seeds and actual photos, test resizing,
HDR and crop/mirror, measure memory, and verify actual 61/100 MP output on
each supported hardware class before discussing release. Do not infer true
performance from the atlas packer or CPU fixtures.

The native density proof writes a window snapshot and real export files for all three settings, using a temporary copy of the input. Use a public photograph with enough highlight/shadow detail to resolve dust.

```sh
"$tools/native-proof.sh" "/tmp/sp-lab-local/Silverphase Film Damage Lab.app" /path/to/public-test.jpg /tmp/sp-cleanliness-proof --cleanliness
```

### Same-scale scan check for macOS lab v0.6.7

We compared one 135/Portra 400 native export (seed 125, three cleanliness
levels) with all 15 full-frame FILM-R 135 original/restoration pairs. All inputs
use a 1,920 px long edge, Rec.709 luma of the encoded RGB, a 3% edge exclusion,
8-connected same-sign residuals, at least six pixels, and bounding-box aspect
ratio below 3 for compact candidates. Native pairs use the same render with
dust/fibres off; scratches are off in both. Real pairs use expert restoration
as the baseline. Those residuals may include retouching, so do not equate them
with physical dust or compare them as population counts.

| Absolute luma threshold | Lab Clean / Standard / More Traces | FILM-R min / median / max |
| --- | --- | --- |
| 12/255 | 12 / 29 / 65 | 24 / 283 / 527 |
| 18/255 | 7 / 21 / 49 | 16 / 150 / 289 |
| 24/255 | 7 / 17 / 34 | 9 / 86 / 150 |

At 18/255 the 135 Standard diameter median/P90 is 3.19/3.39 px; the median
per-frame FILM-R P90 is 4.51 px. Standard's nearest-neighbour median is 0.49
times the fixed-count uniform comparator, versus 0.72 median across real
frames. That puts one rendered seed near the sparser damaged examples for
counts, but more tightly clustered than the typical reference in this set.
This does not settle the default for clean commercial scanning or imply that
a tighter cluster is typical over seeds.

At a 2,048 px long edge, Super 8 native seed 125 yielded 16/37/83 compact
candidates at 18/255. Compared locally with the [first Kinograph scan’s
active frame](https://forums.kinograph.cc/t/scan-examples-of-super-8-material/1970/1):
the dark real strand crosses uneven focus patches, while the strongest
simulated compact marks often read as isolated round specks. The dark strand
is a morphology reference, not a count target. With no matching clean scan,
no Super 8 real/simulated count or point-spread comparison can be inferred.
Neither 16 mm nor 120 is calibrated by this pair of tests.

16 mm and 120 single-level follow-up: the native Standard exports also ran on
16 mm and 120 (square). Compare the 16 mm result against the active frame, not
the sprocket/overscan borders, in [Niagara's 16 mm negative
sample](https://niagaracustomlab.com/wp-content/uploads/2021/04/16OCNHD.png).
The lab example leaves visibly bright isolated marks on a dark background;
the real example is unpaired and its cleaning history is unknown. Do not
tune density or blur from that contrast alone. At the comparable 333 px
width of [Oscans' 6×6 Digital ICE example](https://www.oscans.com/samples.html),
downsampling the native Standard effect leaves only 29 pixels at 4/255 and
none at 12/255. The real before/after clearly changes glass-mount streaks.
This sample demonstrates cleaning changes but cannot resolve normal 120
particles, quantify film-only dust or set a physical scale.

### Local concentration and round-core refinement

The 135 trial redistributes some existing dust from the tighter cluster cores
back into the ambient field. Dust shape, size, alpha, mask and angle are
identical at the stamp level. The 64-seed Standard layout fixture preserves
every candidate; the average per-frame P95 neighbor count within 5% of the
normalized frame falls from 5.11 to 4.23, and the median normalized nearest
distance rises from 0.0323 to 0.0354. These are layout statistics, not counts
of visually resolved dust or a fitted real-scan distribution.

For Super 8 only, the atlas records a compactness score of each dust mask's
55%-of-peak core (covariance axis ratio combined with bounding-box occupancy).
The refinement gently tapers size and opacity, and adds a small optical
footprint, on the tail of **both bright and round and relatively large**
marks. It changed 205 of 3,200 Standard candidates over the same seeds, without
changing their centers or their masks. A legacy atlas without the compactness
field still works, but does not enable that taper. No mask pixels are changed.
Dust tiers, hairs and scratches are unchanged in both formats. Other formats
are not recalibrated. The internal native A/B flag is
`--film-damage-proof-previous-dust`.

Native A/B: the same lab build rendered 2,048 px outputs in both modes,
testing seeds 125, 126 and 133 for each gauge. Scratch-
only and damage-off pixels matched exactly in every pair, and combined
output replayed exactly. At the 18/255 compact-residual test, 135's uniform-
normalized median nearest distance moved from 0.665/0.738/0.902 to
0.760/0.965/0.864. It is less crowded in aggregate, not in every seed.
Super 8 pixels lifted more than 40 levels fell from 2,409/2,473/2,154 to
2,365/2,391/2,142. These are paired-image changes, not calibration of a
commercial clean-scan default. The four-row visual board uses the
same crop on each image pair; it does not redistribute third-party scans.

### v0.6.8 direct recheck against original scans

The v0.6.7-look and v0.6.8 native pairs were both resampled to 1,920 px long
edge before running the same compact-residual protocol as the 15 FILM-R
full-frame originals and restorations. At 18/255 the three v0.6.8 Standard
renders registered 24, 33 and 27 compact residuals (previous: 23, 33, 30).
Their normalized nearest-neighbor ratios were 0.677, 0.841 and 0.799;
all fall inside the observed real-scan range 0.192–0.926 (median 0.720).
At 24/255, however, seed 126 reached 1.155, above the real-scan max 1.098;
the real-scan median was 0.752. Sparse residual maps are sensitive to the
threshold and to background visibility. This supports retaining the
revision to avoid conspicuous crowding, **not** further global spreading.
The simulated P90 spot diameters were 3.64–4.04 px at 18/255, versus a median
of per-frame P90s of 4.51 px for real scans. These damaged-film samples are
a benchmark, not a commercial clean-scan default.

Super 8 local review used four frames from [Kinograph's original scan
thread](https://forums.kinograph.cc/t/scan-examples-of-super-8-material/1970):
the first post's Kodachrome aircraft and puppies, and Agfachrome water;
plus the 1977 Kodachrome CERN shot in post #4. We compared the active gates
normalized to 2,048 px. The new version subdues the most isolated bright
spots. The clearest suspected bright debris in the puppies frame is less
regular in silhouette and its edge breaks up more asymmetrically than the
strongest remaining simulated white dot. Dark strands and the small dark
loop were inspected separately, not used as targets for bright dust.
None of these frames has a matched clean capture or a verified per-mark
label; this supports a shape hypothesis, not a count, polarity rule,
or a format-wide blur change. Keep the candidate density fixed and
focus any further Super 8 work on the remaining bright-core shapes.
