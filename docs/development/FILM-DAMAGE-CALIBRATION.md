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
scan sharpness or final resolution. “Previous Setting” preserves existing
recipes, including the old 135-only 420/84/168-candidate test with unchanged
fibres. Candidate counts are not visible spot counts.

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
