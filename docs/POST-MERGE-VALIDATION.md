# Silverphase post-merge validation

Run in a clean, disposable checkout on a Mac with Xcode and its Metal toolchain.
Use the actual merge commit from `origin/main`, not a feature branch that happened
to build before the merge. Do not run a public validation with private material
overlays. A disposable checkout also keeps generated engine assets and DerivedData
away from the working project.

```sh
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer
export PYTHON=/path/to/python-with-numpy
tools/check-post-merge.sh <exact-main-commit> /path/to/new-results-dir
```

The script builds the unsigned iOS device target without installing it, checks the declared iOS system resource locales and the mobile and desktop localization catalogs, runs the
gallery sizing and Metal recovery regressions, and runs focused macOS tests.
The 24 MP synthetic TIFF round trip tests Film Colour off + film edge on, including
dimensions, 16-bit depth, ICC profile and decode. It never reads private photos.
Use `FILM_COLOUR_BASELINE=/path/to/built/pre-feature-checkout` when a precise
pre-feature pixel comparison is required. Without it, that comparison is
reported as skipped, not implied by the overall result.

Keep the exact commit and the logs. Report failing and skipped checks separately.
The focused gate is not a full-suite pass and does not replace release signing,
real RAW fixtures, device memory limits, or visual testing.

## Short device pass when these surfaces change

- **Duo, camera:** folded, hold the phone in both landscape directions and fold
  or unfold with the camera open. The control bank stays put when folded.
- **Duo or standard iPhone, editor:** use an existing RAW with a crop. Fit with
  the inspector open, zoom to original pixels, pan, then hold for original
  comparison. Watch for seams, ghost images, jumps and termination.
- **Gallery:** when testing an edge fix, return from editing and re-open the
  same RAW twice. Check both the cached first frame and the settled preview.
- **Export and locale:** on an HDR/large RAW, export once with Film Colour off
  and film edge on; verify the resulting file opens. For localization changes,
  check the control labels in the live picker/settings, and a system surface
  such as Shortcuts if affected. Note platform, language and build.
