# Film Damage Lab: calibration and reproduction

[完整实扫校准记录（简体中文）](FILM-DAMAGE-CALIBRATION.zh-CN.md) · [Original research log](FILM-DAMAGE.md)

## Current scope

**v0.6.15 is the macOS lab inspector follow-up to v0.6.14**, built only when the
Swift and Metal lab flags are both enabled. It uses the v0.6.14 renderer, which
passed fit-size whole-photo review across 19 tested physical apertures spanning
all ten gate settings, including representative Custom sizes. It is not a public
release. The review does not establish typical scan
density, iOS behaviour, HDR export parity, or native export for 61/100 MP originals.

In **Scan / Output**, **Film Damage** is a separate **Experimental** block.
**Dust & Fibres** and **Scratches** are independent and default off. The dust
row reveals **Scan Cleanliness**: **Clean**, **Standard** and **More Traces**
apply across all gates, including Custom. With a given seed, these tiers retain
20%, 40% and 100% of that gate's dust candidates and about 40%, 70% and 100% of
its fibre candidates (rounded down). Switching tiers keeps surviving positions,
shapes, physical sizes and optical response. New recipes use Standard; prior
recipes with no tier keep their previous result until a tier is chosen. Standard
is not a measured industry baseline, and candidate counts are not counts of
visible marks.

Turning on Scratches reveals **Film Advance**. Turning either effect
off hides its settings without clearing them. **Regenerate** changes the edit's
seed when at least one effect can render. The two blocks reset their own controls:
the experimental block does not change scan sharpening, paper glare or highlight
expansion, and resetting Scan Rendering leaves Film Damage alone.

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

### Longer multi-gauge acceptance run (v0.6.9 candidate)

**Do not mix observation, calibration and regression checks.**

- 135: retain the v0.6.8 distribution. The three-seed real-scan recheck did
  not support spreading the strongest dots any further. FILM-R is still a
  damaged-film cohort, not a clean-scan baseline.
- Super 8: compare baseline, compact irregular-mask substitution, and
  substitution with an asymmetric local focus footprint. All three use the
  same atlas mask collection, placement, sizes, alpha and tiers. The third
  is the trial default. It modifies only a tail of large bright round marks,
  does not change dark marks or apply a gauge-wide blur, and does not alter
  the source masks. The local focal gradient narrows one side's sample
  footprint while preserving each mark’s declared footprint bound and a direct core.
- 16 mm: inspect the [Niagara negative sample](https://niagaracustomlab.com/wp-content/uploads/2021/04/16OCNHD.png)
  and nine time-separated frames from a [Gamma Ray archive transfer](https://archive.org/details/GemsOfSongDeannaDurbinD.D.TeoliJr.A.C.).
  These are more than one scan workflow but the nine frames are one archive
  title, not nine independent rolls. The [ARRISCAN 16 mm restoration case](https://www.arrirental.com/resource/blob/32344/498edf1a617227830ebba3a7cc0dc989/2012-4-arri-news-english-data.pdf#page=17)
  also documents scratching and treatment separately. Keep 16 mm independent
  of the Super 8 experiment; these are not matched clean-scan density labels.
- 120: inspect the [Canadian Film Lab full-frame 645, 6×6 and 6×7 scans](https://canadianfilmlab.com/2024/12/12/new-full-frame-scans-for-medium-format-film/)
  and the separate [Oscans 6×6 ICE control](https://www.oscans.com/samples.html).
  Film borders were excluded from the comparison. The Canadian examples
  provide real frame geometry and appearance, not a known cleaning history
  or a matching pre-cleaning capture. The ICE example has contamination on
  the glass mount. Keep the three 120 shapes and their own physical scaling,
  but do not tune their density or add Super 8 softening from these references.
- Other supported gates/custom have deterministic layout/geometry coverage
  only, not independently scan-calibrated density.

Eight native Super 8 seeds ran across all three looks. Twelve affected
bright features were measured at the same coordinates. Median core
compactness was 0.838 / 0.654 / 0.688, median span 12.0 / 12.5 / 12.5 px,
and the low-to-high-threshold area ratios were 1.455 / 1.500 / 1.640.
Total pixels lifting luma by more than 40/255 across all eight scenes/seeds
were 15,924 / 15,808 / 15,829. The combined profile is not a uniform
brightening or weakening. Three exploratory suspected bright flecks in one
real Kodachrome frame, after subtracting the local image background, had
55%-core compactness 0.665 / 0.522 / 0.272 and spans 12 / 18 / 10 px.
They are not labeled dust, not a sample population, and the locally
estimated peak is not directly comparable to the mode's paired native
difference. Shape-only looked more clipped in some dark patches; the
combined variant better preserved transitions without increasing the total
bright-pixel burden. Keep it for user review, not as proven real-scan parity.

The 640 mode/format/seed fixtures isolate 83 substitutions in 3,200 tested
Super 8 Standard candidates. Across native output, 135, 16 mm, 645, 6×6 and
6×7 controls matched pixel for pixel across the lab modes; so did Super 8
effect-off and scratches-only files. No source photos, debug UI controls,
or third-party scans have been added to release bundles.

Native batch: 38 proof runs across the standard lab raster sizes and another
two on a source large enough to reach an actual 2,560×3,840 export. The
first requested 3,840 test on the smaller input had clamped to 2,247 px and
was not counted as a 4K pass. The second source passed exact no-effect,
scratch-only, deterministic replay and a non-empty candidate difference.

Mac high-pixel smoke checks: 7,811×7,811 (61,011,721 pixels) and
10,000×10,000 (100,000,000 pixels) both ran the five native PNG outputs
from artificially upscaled public NASA input. Dimensions were exact,
combined outputs differed from bypass, and repeat combined PNGs were
byte-identical at each size. Minimum reported free memory was 29% and
22% respectively on this 16 GB Mac. This validates those two allocations
and deterministic effect rendering in one lab condition; it does not
validate raw decoding, typical latency, sustained batch thermals, iOS,
HDR export, or additional image detail at that source resolution.

### Mac appearance gate before iOS or RAW performance work

Freeze the v0.6.9 effect. Twelve gated native cases used a colored photograph
and a dark/high-contrast photograph, each at Super 8, 16 mm, 135, 645 (56×42),
6×6 (56×56), and 6×7 (69×56); a separate stock set covered Super 8 Ektachrome,
16 mm Vision3 500T, and 135 Ektachrome. The native test i/o side flag now
allows a preset 120 short-side anchor: setting a numeric custom length
would activate Custom and has not been used as proof of a named gauge.
Earlier 6×7 regression renders anchored 56 mm to the long edge; their
equality still tests isolation, not the true medium-format physical scale.

The whole-frame visual check used a 670 px long edge and the cropped check
used one export pixel per image pixel, 1,920 px long edge before cropping.
Each has the same scene with effects disabled, just dust/fibres, just
scratches, and both. Film grain was deliberately off to isolate the
effect. It does not establish the look with normal grain or HDR enabled.

- **135:** on matched content, Portra FILM-R frames 1 and 3 gave 16 and
  170 compact visible residual candidates at 18/255, while Standard placed
  over their manually restored counterparts measured 17 and 17. Scene and
  format are matched; the rendered tone differs, so use each branch's own
  no-effect reference. The current setting reads close to the less
  damaged case, not the heavily damaged frame or an industry default.
- **Super 8:** dust/fibres alone were acceptable for a test iteration, but
  the combined Standard look did not pass the dark-scene gate. Seed 143
  produced a continuous bright scratch even at 670 px. In the scratch-only
  file the peak absolute encoded-luma difference was about 100/255 in
  Portra and 107/255 in Ektachrome. This is not proof of population
  frequency. Keep the dust layer stable, and target just the conspicuous
  bright tail of Super 8 scratches before reviewing the combined default.
- **16 mm / 120:** in these examples, isolated tracks were not as
  conspicuous at fit size. The two everyday 120 seeds produced no tracks;
  separate stress seed 125 tested each true medium-format geometry, with
  scratch-only peak fit differences about 30, 31 and 22/255 (645/6×6/6×7).
  This is a visual check, not density validation against unmatched real
  scan examples. Do not apply a global weakening from the Super 8 failure.

All results are from Mac only. No rendering parameters were changed by
this review; it defers iOS and real large RAW work.

### Super 8 bright scratch source audit (v0.6.10 lab)

Tracing the prior dark-scene failure through the real seeded planner found
one bright mark at normalized center (0.73648, 0.27393), with a 0.724 mm
length, 0.00639 mm core and alpha 0.456. Both film stocks selected
`scratch-532`. Its trimmed median/90th-percentile ridge strengths are
0.569/0.643; the center holds close to peak across much of the line. The old
selector ranked only the physical length-to-core ratio, not the mask's
along-track transmittance. Direction remains a physical property of film
transport; making the track bend is not the proposed fix.

For causal testing three existing masks were resampled into only that atlas
slot with its position, dimensions, seed and alpha fixed, while all other
pixels in the texture remained identical. In the Ektachrome 670 px preview,
`scratch-343`, `scratch-241` and `scratch-221` yielded peak differences
94.2, 89.0 and 120.7/255 (original 107.0/255). At an absolute luma difference
of 42/255, the longest component was 23, 21 and 38 px respectively, versus
62 px with the original. A swap can help, but ratios and any single peak
are not sufficient to select materials.

The new selector leaves atlas pixels unchanged. It measures along-track
core variation on all 81 existing masks and substitutes only high, steady
bright Super 8 sources with a compatible, more modulated mask when one is
available. Original slot reservations and random draws are preserved. Other
gauges, dark scratches, placement, length, core, polarity, opacity, dust
and fibres are unchanged. Older atlases lacking the measurements fall back
to their old selection. The synthetic atlas is still local to the lab.

With the final compiled selection, seed 143 uses `scratch-241`. The
Ektachrome fit peak fell from 107.0 to 90.0/255 and the longest segment at
42/255 fell from 62 to 21 px; Portra went from 61 to 21 px. All five
targeted native Super 8 comparisons (four seeds, two stocks) shortened
that bright segment, but one holdout's peak increased from 105.4 to
109.8/255. It is a repeatable improvement to the continuous painted-line
appearance, not a guarantee that every bright spot is weaker. The dark
Super 8 control, 16 mm, 135 and 6×7 were pixel-identical; off/dust-only and
seed replay checks also passed in all native pairs. This remains an
appearance test without grain; no iOS or large-RAW work was run.

### Grain-on Mac appearance gate (v0.6.11 candidate)

Keep v0.6.10's mask selection, geometry and dust/fibre settings. A nonzero
soft shoulder acts only on positive scatter in the strongest Super 8
bright scratch samples. It leaves the low-amplitude response untouched,
rolls off progressively in encoded working luma, and recovers the linear
mix via the inverse encoding. This is not a fixed output code-value
cutoff and does not blur the image, dissolve the scratch, change its
seed/physical core/axis, or alter grain or other gauges.

Reference: [PFClean's camera-original Super 8 Ektachrome scanned/restored
demo](https://www.pfclean.com/post/restoration-super-8-ektachrome-film-scratches).
The active image (without labels, sprocket and wipe) was viewed at a
670 px long edge, alongside the native trials. Three separated frames
are one reel, not three independent samples. Their photographed sky and
dark ground show low-contrast intermittent/variable marks. Local
cross-track luma differences are an observational check; we have neither
a clean raw acquisition nor the original scan pass metadata. We also
ran the native candidate on the restored half of the same scene privately
for a same-content comparison; the processing/film tone differs and the
original pixels are not recycled into a mask or deliverable.
The archived scans and references remain unbundled.

There were 36 native proof runs for no shoulder and trial values 0.12,
0.17 and 0.23 (including one no-grain control). We enabled normal grain
for the verdict and verified the no-damage base differs with grain on
versus off (over 1.13M full-size pixels changed by >2/255 on the dark
control). For each mode we compare against its own same-grain base.
Across five previously difficult dark views, the 0.12 trial lowered the
670 px peak from 77.2–108.8/255 to 36.9–41.2/255, with no connected
segment above 42/255. In the 1,920 px native file those same marks still
span 160–200 px at the weaker 18/255 measurement. With the two most
difficult views at 0.23, bright lines were still appreciable in the
whole image; with 0.17 the lines were less distracting, but still left
3–10 px bright sections across the five dark views. In the same-content
Ektachrome reference scene the v0.6.10 fit peak was 21.6/255 and 0.12
yielded 17.4/255; the actual reel's faint measured trace(s) are not
reproduced exactly. These thresholds summarize observations and do not
set a universal real-scan contrast target.

Keep 0.12 for the isolated lab. At normal viewing size with grain it
avoids the white-stroke artifact on the tested dark views, while the
native-size check still reads as a physical scratch. Other gauges,
the Super 8 dark-scratch control, dust-only and bypass outputs matched
pixel for pixel across trials; same-seed combined replay passed.
This is a Mac visual sign-off for the lab candidate, not release
acceptance or proof about real RAW, iOS, HDR or every scanner.

Final default-path recheck: three cases (the two previous dark failures
and the matched Ektachrome reference scene) reproduced the trial's off,
dust, scratch and combined files exactly, without a shoulder override.
Holdout 152 with grain on had a positive fit-size maximum of 41.1/255,
no bright pixels at 42/255, and a visible positive scratch span of 125 px
over 18/255 in the native image. It also contains a separate negative
scratch (fit maximum absolute darkening 69.3/255). We inspected it
separately and did not erase it or classify its darkening as an
overbright pixel. The default screenshot and native-detail review pass
the bright-track visual gate in this set; all materials remain unchanged.

### Whole-frame reassessment (Mac v0.6.12 trial)

The previous section passed the bright-scratch adjustment, not whole-frame appearance. This review starts at normal viewing size: does the subject come first, do separate highlights make shadows look sprinkled with dust, and do the marks and grain belong in the same image? Viewing at 100% is diagnostic, not the acceptance criterion.

- **Super 8:** Review the matched PFClean original and restored scene, and use Kinograph material from other rolls as an external reference. Add the native on/off damage difference in linear display RGB to the same restored plate to avoid double grading or grain; also inspect native app output. Several Standard seeds showed separated bright flakes distracting from the shed on the dark lawn, unlike the original scan. Compare 0.45 and 0.68 attenuation for larger bright debris in shadows. The independent randomized-order review preferred 0.68 in both matched seeds, a held-out dark scene and a bright scene. This is maximum mixing adjustment, not 68% fewer marks. Size, counts, positions, fibers, dark dust, scratches, grain and bright areas are not adjusted together. There is no whole-image blur.
- **135:** Review FILM-R color-negative and reversal originals, manually restored counterparts and simulations on the same plate. Damage generally remains secondary at normal viewing size. Do not lower density globally or treat the samples as the population distribution of ordinary scans.
- **16 mm and 120:** Add the [MCA same-frame 16 mm new scan / earlier transfer](https://mcachicago.org/stories/editorial/uncovering-the-mcas-history-a-16mm-film-preservation/) and [Paul Newbery's 645 lab / camera scans of one negative](https://paulnewbery.co.uk/home-scanning-medium-format-film/) to the Niagara, Gamma Ray and Canadian Film Lab 645, 6×6 and 6×7 references. Scan optics, cleaning, sharpening and grading confound differences. Do not copy the old transfer's softness into 16 mm or infer typical 120 dust counts from curated lab images. Leave both presets unchanged; no quantitative calibration of their typical cleanliness is signed off.
- Grain-on native Mac tests include bright and dark scenes, three cleanliness settings and different seeds. Third-party scans are local evaluation references, not extracted or distributed as materials. This does not establish scan equivalence for all gauges or cover iOS, HDR or large RAW workflows.

### Super 8 colour-reversal whole-frame trial (Mac v0.6.13)

- The .68 shadow response from v0.6.12 stops larger bright debris looking painted on black, but the same bright-biased population remained active in all Super 8 stock types. The [Kinograph scanner operator's Agfachrome, Moviechrome and Kodachrome examples](https://forums.kinograph.cc/t/8mm-super-8-16mm-scanning-resolution/2297/5), the [uncleaned Kodachrome source notes](https://forums.kinograph.cc/t/super-8-enhancement-progress-report/2248/35) and the PFClean Ektachrome source include dark attenuation marks. Other rolls show bright contamination too. Source capture, source sharpness, dust selection and cleaning differ; this supports testing a mixed population, not measuring a representative polarity ratio. The three Kinograph stills are distinct footage but one operator.
- Keep exactly the same seeded masks, physical footprint, location, number and nested cleanliness tiers. Known colour-reversal stocks in the Super 8 lab now use a .34 bright draw instead of .74; affected compact dust marks become lower-mix dark attenuation. Previously dark marks are unchanged. Leave the existing shadow response on bright debris. Do not touch hair/fibres, scratching, grain, image blur, tone mapping, different gates, colour-negative, monochrome or disabled film colour. The draw is an implementation profile, not 34% of particles measured in scans or a hard rule for reversal film.
- Whole-frame shuffled order compared .74, .53 and .34 with grain on: two Standard seeds and three cleanliness tiers on the PFClean shed; two bright lotus seeds; a separate dark scene and a light-tabletop holdout. The PFClean before/after is a same-scene diagnostic, not pixel-aligned ground truth. The tabletop base is a FILM-R reversal scan of another gauge, used to stress a very bright flat region under the Super 8 profile, not a matched Super 8 subject. The chosen .34 reduced visible clusters of pale points in dark areas without a distracting dark pattern on the bright subjects inspected. Real examples do not justify shifting all dirt dark or adding blur to the whole image.
- 32 native renders in the comparison matrix. Four no-change controls (Super 8 colour-negative / 16 mm / 135 / 120) matched all PNG bytes between trial values; scratch-only and bypass were identical in every tested case and combined replay also matched. New layout fixture checks every gate, 96 Super 8 seed/tier combinations and preserves exact positions, masks and physical footprints. Normal-size judgement remains the gate; diagnostic thresholds at 670 px are not a defect count measured from real scans.
- No new calibration claims about 16 mm or 120, and no iOS, HDR, or large RAW acceptance. Third-party frames remain outside the repo and distributable package.

A separate default build, with no polarity override, reproduced all five output files byte-for-byte in ten runs, including the three same-scene cleanliness tiers, the two holdouts and the four unchanged controls.

### All-gate whole-frame acceptance (Mac v0.6.14 trial)

The acceptance criterion is the view of the whole photograph at normal size. Standard should read as a photograph first, even on a blank bright or dark surface; Clean is not guaranteed to be dust-free; More Traces may visibly age an image but should not look like digital grit. A large gate may show much less dirt at fit size: verify the pixels rather than inflating the traces to make the UI look more responsive.

- Use the ten app gate entries. The 19 physical test cases are Super 8, regular 16, Super 16, Super 35, 65 mm, 110, APS, 135; 120 at 645, 6×6, 6×7, 6×8, 6×9, 6×12, 6×17; and Custom at 4×4, 4×1.33, portrait 24×36 and 200×50 mm. The 120 tests use a physical 56 mm **long** edge for 645; square and larger formats use 56 mm **short**. Different camera masks and lab cropping can change the exact dimensions. The Custom entries cover both UI long-edge bounds and two anchor/orientation choices, not all possible aspect ratios.
- Five renders per aperture, all with native grain: dark Earth scene at Clean/Standard/More Traces with seed 172 unchanged; a textured colour scene with bright and relatively flat areas at Standard (327); a high-contrast scene with a light table and a dark backdrop at Standard (604). Keep the input and export at the intended aperture ratio, render a 1,440 px long edge, and judge fit-size sheets before inspecting individual marks. Each case also exports bypass, dust/fibres, scratch-only and replay PNGs to verify identity and effect paths. The public visual sheets for this matrix use only the Earth source; the other two test inputs and third-party scan references remain local.
- The baseline issue was at the minimum Custom size. The 4 mm wide strip saw the same small-format dust reservoir as much larger frames, so there were conspicuous clusters of bright debris in shadows and the flower. The same minimum-size set also produced hard bright strokes. Sample only the dust reservoir that a smaller area would see, anchored to existing Super 8 and regular 16 densities; retained marks are identical, the three tiers are nested, and fibre placements are unchanged. Limit just the strong bright track scattering below Super 8 area using the existing soft response, without substituting, shortening or redrawing the track. Ordinary Custom frames, named apertures and previously saved nil-tier recipes are unchanged by this adjustment.
- New recipes start at Standard rather than the legacy full-density fallback. A missing cleanliness field still decodes as nil, preserving earlier sidecars. The proof option for exercising the fresh constructor is --film-damage-proof-fresh-recipe; use it without --film-damage-proof-cleanliness.
- Read these as perceptual Mac lab checks, not a determination of how much dust a typical scan from each gate contains. The original/repaired references for Super 8 and 135, the 16 mm same-frame processes and 645/6×6/6×7 scan examples give separate visual controls. Super 16, Super 35, 65 mm, 110, APS and the other evaluated physical sizes get their own native before/after visual review, not a claim of exact scan pair calibration. No new scan assets are required for this result. There is no iOS, HDR, or large RAW verification in this matrix.

| Normal-view Mac result | What stayed visible |
| --- | --- |
| Super 8, regular 16, Super 16 | Pass: fine debris and occasional transport marks read as scan texture, not a solid effect layer. |
| Super 35, 65 mm | Pass: fine and increasingly faint marks, with picture detail unchanged. |
| 110, APS, 135 | Pass: some visible points in 110, subtler APS and 135; none pulls attention away from the main subject in the reviewed frames. |
| 120 645, 6×6, 6×7, 6×8, 6×9, 6×12, 6×17 | Pass: progressively finer at fit size; the last wide apertures can look almost clean, though outputs differ and still have visible marks at native size. |
| Custom 4×4 and 4×1.33 mm | Fail before, pass after: the small aperture no longer shows a shower of white flakes or hard bright lines at fit size. Retains visible dust and soft traces. |
| Custom 24×36 portrait and 200×50 wide | Pass unchanged: no artificial banding or oversized defects caused by orientation or the upper limit. |

The post-change verification contains a second run of the 95-case matrix (85 byte-identical controls), 10 final extremal Custom rechecks and 19 fresh recipe checks matching explicit Standard independently. At 670 px fit the 4×1.33 mm dark case's dust-only pixels lifting luma by at least 32/255 fell from 553 to 103; a separate bright-colour case went from 886 to 87. These are diagnostic differences from the same native baseline, not spot counts from a real scan.

### Matched demonstration plates (Mac v0.6.14)

These prepared demonstration plates come from native PNG export at commit
`8e7bf7a`, with the 374-mask v0.6 atlas. Each endpoint is 1,440 × 997 px
(Super 8, Ektachrome 100, Standard, with grain enabled). Each pair uses the
same plate, framing, print, exposure and seed. “Off” disables just Dust &
Fibres and Scratches, not the film simulation or grain. These are examples
of the Mac lab, not photographs of damaged film or proof of scanner behaviour.

| Plate | Input, recipe and use |
| --- | --- |
| Photograph | The [project-approved pink lotus reference](../site/plates/raw.webp), a display-decoded image, not the RAW file. Center crop to the intended gate and render with seed 172. This pair is for judging the whole image at a normal viewing size. |
| Black field | A generated flat RGB (12, 12, 12) image, with automatic exposure switched off so the plate retains a black appearance. Use seed 152. Export both controls off, both on, Dust & Fibres only and Scratches only. There is no added contrast, enlargement of the marks or increase in density. Against black, light traces are easier to see and dark traces are not; this is a diagnostic, not a substitute for the photographic pair or real-scan references. |

Use the grain-on native proof path with
`--film-damage-proof-format 'Super 8' --film-damage-proof-side long
--film-damage-proof-stock kodak_ektachrome_100 --film-damage-proof-size 1440
--film-damage-proof-cleanliness 1 --film-damage-proof-with-grain` and the indicated
`--film-damage-proof-seed`. For the black fixture, use a saved recipe with
film auto-exposure off; do not adjust the image after export. The demonstration
WebPs convert all endpoints from the embedded Display P3 profile to sRGB
with the same transform, retain the resulting pixels losslessly and omit the
export metadata. The stitched stills place the off view left and the on view
right; neither slider endpoint has a baked label.

The combined/replay native PNGs matched byte-for-byte for both plates. After
the common sRGB conversion, 6,438 of 1,435,680 pixels differ in the lotus pair
and 12,171 in the black pair. On both plates, every differing pixel is within
the footprint of one or both independently rendered effects. These checks
establish alignment and isolate the toggles; they are not counts of real
defects. The lotus reference is for Silverphase demonstration only, not a
RAW redistribution or broader photo licence. The black fixture is synthetic.
No third-party scan, private original, sidecar or mask archive is included.
