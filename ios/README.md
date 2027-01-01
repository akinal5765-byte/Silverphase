# Silverphase iOS editor

[简体中文](README.zh-CN.md) · [English](README.md)

The editor supports a persistent local library, an in-app camera that develops captures with the selected film, native process navigation, and batch editing and export. Captures taken from the lock-screen Camera Control cannot be written to Photos while the phone is locked, so the extension stages the original and the app writes the developed print to Photos once the device is unlocked and the capture is in the local library, matching the in-app camera's save policy.

Native iOS editor based on **the current desktop product**, with its full-width
canvas and floating process panel. Ordinary iPhones open film/paper lists inside
that panel; Duo and iPad retain the bottom material browser. The [dated ordinary-iPhone captures](../screenshots/ios/2026-11-02/README.md) show the 2026-11-02 phone layout, before the 1.1.2 material-entry changes; historical upstream screenshots and the FTP PoC UI are not its specification.
The desktop implementation in `EditorWindow.swift` and `RightPanel.swift` is the
reference for hierarchy. FTP is not required by this application.

This is the first working editor integration, **not completed desktop feature
parity**. It uses the current repository's C++/Metal engine, product profiles,
licences, catalogue and JSON scalar type. The earlier iOS PoC's build approach
and simulator texture compatibility fix have been brought forward; its older
engine and receiver have not been copied into this product.

## Library photo viewer

Tap a photo in the grid to review it before editing. The viewer supports
horizontal swipes and a filmstrip, rating and flagging, quick film selection,
photo information, and export. Tap **Edit** to open the existing editor, or press and hold the image to compare with the original. Actions are split between top and bottom on iPad and ordinary iPhone. Duo uses the system side rail when folded or unfolded in landscape, and top and bottom controls when unfolded in portrait.
The library menu's **Format** filter uses only original file formats present
in the library; camera RAW extensions such as DNG and ARW remain distinct
when both are present. The existing batch-edit and RAW-only actions remain
available.


## Device usability

Conventional iPhones run in portrait only, with vertically scrolling film/paper
lists, a compact process bar and a floating,
height-limited inspector over the canvas. The top bar contains Back, Export and
Menu; undo/redo are in the menu. Status sits immediately below the toolbar,
independent of image zoom and comparison. See the [iPhone and iPad real-photo screenshots](../screenshots/ios/2026-11-27/README.md).

Duo retains side navigation when folded or landscape and uses floating tools
when unfolded in portrait. iPad retains top navigation and a right inspector.
Simulator layout coverage does not establish equal real-device touch, memory or
export performance. The deployment floor remains iOS18.

### Known limitation: Camera Control before authentication

On iPhone 17 Pro and iPhone Duo, pressing the physical Camera Control before
device authentication can open the lock-screen capture extension with a live
viewfinder while the shutter is unavailable, or the viewfinder can briefly
freeze. On Duo, device logs show the system Camera app's lock-screen prewarm
taking camera access from the extension. The cause of the 17 Pro shutter issue
has yet to be confirmed from device logs. Pressing Camera Control after
authentication worked on both devices during testing. The on-screen Silverphase
control requests authentication and opens the camera in the main app.

This remains an accepted, unfixed limitation from 1.2.0, still pending acceptance for 1.2.1. The pre-authentication
entry point is a system-mandated capture extension: the framework requires a
live camera view on launch and offers no way to demand authentication before
the extension opens, so the main app cannot take over earlier without dropping
Camera Control support entirely. In-app capture and the develop, reveal and
Photos-save handoff that follow it are unaffected.

### Known issue: intermittent black 1× RAW captures on iPhone Duo

Observed on 2026-11-13. Some 1× Bayer RAW captures and their exported HEIC
images appeared nearly black. Later captures looked normal. Two affected DNGs
had eight byte-identical image tiles out of sixteen, repeated in both files.
Two nearby comparison captures had sixteen distinct tiles each. All four
reported 0 EV exposure compensation. The anomaly is present in the source DNG
before development or HEIC export. The cause remains undetermined.

If it recurs, retain the original DNG and matching HEIC, note the capture
time and camera settings, and collect the system camera logs around that
time. Keep private photos and logs outside the repository.

## Installation and downloads

Install Silverphase on iPhone or iPad from the [App Store](https://apps.apple.com/app/id6829987567). Join [TestFlight](https://testflight.apple.com/join/uwY3ZYJp) for beta builds. See [App Store distribution](APP-STORE.md) for the release record.

Historical unsigned device IPA builds are available through [GitHub Releases](https://github.com/akinal5765-byte/Silverphase/releases). Users handle signing, provisioning and installation; the Increased Memory Limit entitlement needs appropriate support. The public IPA excludes personal profiles and local experiments. See [binary releases](../docs/BINARY-RELEASES.md).

## Build

Use Xcode 27.1 with its Metal Toolchain installed. Set `DEVELOPER_DIR` for the
command when the machine's selected developer directory points at Command Line
Tools; changing the global Xcode selection is unnecessary.

```sh
python3 ios/Silverphase/Tools/gen-project.py
DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer \
  xcodebuild -project ios/Silverphase/Silverphase.xcodeproj \
  -scheme Silverphase -configuration Debug -sdk iphonesimulator \
  -derivedDataPath /tmp/silverphase-ios-derived CODE_SIGNING_ALLOWED=NO build
```

For device compilation, use `-sdk iphoneos`. To run on a phone, select a development
team and signing identity in Xcode. The new bundle ID `com.silverphase.editor`
does not replace the earlier FTP demo. No device provisioning or installation
is performed by the build script.

When signing a device build produced with `CODE_SIGNING_ALLOWED=NO`, sign embedded
Mach-O libraries (including `Silverphase.debug.dylib` and `__preview.dylib`) before
signing the app bundle with its provisioning profile and entitlements. Verify the
whole bundle with `codesign --verify --deep --strict` before installing. Signing
only the outer app can install successfully yet terminate at launch with a DYLD
“missing code signature” error. Confirm both launch and a surviving device process;
an installation success alone does not verify startup.

The build phase compiles all current engine translation units, separately
compiles engine kernels with safe/precise float32 math, and bundles current
constants, base/product profiles, catalogue, packaging artwork and licences.
Its cache includes source/header hashes, SDK/compiler identity and build-script
content. iOS uses `AppResources/`: a root `Resources/` directory causes Foundation
to misidentify this as an old-style macOS bundle and lose its bundle identifier.

The desktop catalogue and JSON scalar types are referenced as source files,
not copied. Regenerate the desktop project after shared source extraction:

```sh
python3 modern_UI/Spektrafilm/Tools/gen-project.py
python3 ios/Silverphase/Tools/gen-project.py --check
```

The source version is **1.5.4 (33)** for the app, control widget, and locked camera extension. The [App Store](https://apps.apple.com/app/id6829987567) and [TestFlight](https://testflight.apple.com/join/uwY3ZYJp) show the builds available to install; a source tag is not an App Store release. [Current download guide](../docs/BINARY-RELEASES.md) · [1.5.4 source notes](releases/1.5.4.md) · [1.5.3 source notes](releases/1.5.3.md) · [1.5.2 source notes](releases/1.5.2.md) · [1.4.5 source notes](releases/1.4.5.md) · [1.4.0 history](releases/1.4.0.md) · [1.3.1 history](releases/1.3.1.md) · [1.3.0 history](releases/1.3.0.md)

Before bumping the app version, add a new entry at the top of the in-app
Version History in `SilverphaseApp.swift` and update the locale catalogs.
`Silverphase/Tools/check-release-history.py` verifies the newest note matches
the bundle version; keep earlier entries as history.

## Current behavior

The portrait iPhone editor, including unfolded Duo, uses a floating height-limited inspector over a stable canvas and a compact process bar with a native toolbar segmented control for glass selection and tracking. Folded Duo and Duo landscape place a vertical segmented control inside the system side toolbar instead of relying on tab-bar overflow; the system hinge state distinguishes folded from unfolded portrait. Export/menu actions and hold-to-compare, glass panels and shared tick rulers remain available. iPad shares the native segmented process picker as a horizontal icon-only control in the same native top toolbar row as back/export/menu actions, with its right inspector and bottom browser. Its canvas extends behind transparent chrome while controls respect the safe area. The layout and components are specified in [DESIGN.md](DESIGN.md).

Crop now compiles the desktop `Geometry.swift` directly: free/aspect-locked framing, eight touch handles, moving/redrawing, ±45° straighten, orientation, quarter turns and flips. Preview and export use the same inverse pixel mapping. The frame stays level while straightening; framed-film input can be edited on the original before the film gate is applied. Full desktop parity still excludes half-frame pairing.

System Photos/file import, per-photo edits, undo/redo, EXIF, RAW white balance, scene latitude, film/development/print/scanner controls, film edges and date backs are connected. Imported originals, per-photo recipes, crop geometry, ratings and flags persist in the app-owned local library across cold starts. The library is the launch screen; tapping one photo opens the viewer. Open **Edit** there for the single-photo editor, which does not show a filmstrip. Multi-photo editing shows only the chosen batch. Settings and export recipes persist independently. The system Photos picker accepts RAW, JPEG, HEIC/HEIF, PNG and TIFF after validating their contents. It preserves the offered file and colour profile, shows the saved original format in the library’s Photo Info, and prefers RAW. With Photos read access it checks the selected asset’s original and alternate resources for RAW. With limited or denied access it can still import the picker representation, and rejects a non-RAW file when the picker identifies the selection as RAW. RAW-only white balance and lens correction controls remain hidden for rendered photos.

The editor has six tools: **Capture, Film, Darkroom, Grading, Film Appearance, and Crop**. **Grading** has three tools with independent bypass and copy settings. **HSL** adjusts hue, saturation and lightness in eight colour bands. In **Colour Wheels**, select shadows, midtones or highlights. Drag around the wheel to choose a hue and outwards to add colour, or use the rulers for fine control. Double-tap the wheel handle to reset only its hue and saturation, keeping lightness and the other wheels. Increase Balance to extend the highlights and Blending to soften transitions. In **Global Colour**, Vibrance favours muted colours and Saturation affects the whole image. Bypass keeps your values. Grading acts on the finished ProPhoto image and skips Cineon DI.

Use **Capture** for metering, exposure and RAW white balance. Supported RAW files can match the embedded camera preview per photo. On iOS/iPadOS 27 and later, Silverphase prefers Apple RAW 9 when offered for the file and uses the system default if unavailable or the attempt fails. RAW local contrast is independent of sharpening and is off by default.

Use **Presets…** to save a local edit preset and apply it to one photo or a selection. This does not change your export recipe. Set the finished image size in Export. If a photo already has a custom simulation size, Film → Process actions → Restore Original Simulation Size returns to source sampling. JPEG, PNG and TIFF exports write the local library rating to `xmp:Rating`.

Preview quality is automatic: screen-sized fit, coalesced live adjustment, and progressive viewport detail up to native pixels. Double-tap or the menu switches fit/1:1. Settings retains low-power priority, crop effect rescaling, DI blue compensation and cache release; no fixed preview resolution picker. Output resolution is independent of preview. Export provides batch scopes, recipes, naming, JPEG/PNG/16-bit TIFF/Cineon DI, output spaces, metadata/location policies, TIFF previews, file-folder collision policies and add-only Photos saving. Per-process memory guards still apply.

The desktop scalar defaults are captured in `DesktopControlDefaults.json` and checked by the desktop contract test. `Tools/merge-neutral-filters.swift` preserves the full base calibration database while merging product additions. The canvas/output conversion reuses the desktop output shader; the engine remains scene-linear ProPhoto float32.

See [CONTROL-AUDIT.md](CONTROL-AUDIT.md) for every process control, default/range, feature gate, known missing desktop feature and colour measurement scope. Full desktop feature parity is not claimed.

## Locked-camera film and orientation

Open the camera from the library. The interactive top status strip fits the
most important current capture settings into the available width; tap a status
to open its control. The horizontal six-dot button opens the full capture
controls for flash, output aspect (including XPan and 2.35:1), file format,
metering, film exposure, composition aids, physical film format, film halation,
grain, diffusion and live preview. Supported hardware aperture appears in the
same panel. Choose a tile to reach its options or ruler; flash preferences are
remembered by the main app. A rear portrait camera offers only the focal lengths
supported by its current depth-delivery format.

Halation starts at **Follow film** (1×), with High, Medium, Low and Off choices;
grain starts enabled at 1×. Turn either off without losing its multiplier.
Diffusion starts off and keeps its previous strength (initially 0.5).
Double-tap a ruler to reset it. The app remembers effects for future shots.
The focus-reticle EV drag adjusts the same film exposure offset in 0.1 EV steps;
the ruler supports finer 0.01 EV adjustment. Physical film format sets the
effect scale independently of output aspect ratio. Changes leave earlier
photos and originals intact. Grain appears after development. Only the native
film preview shows spatial halation.

The locked camera inherits the film, metering, effects, framing and format
preferences through `CameraCaptureIntent.appContext`. The extension has no film
picker. Adjustments there last for the session. Each locked original carries
its own recipe. Import resolves the film and paper or direct scan before the
first render. Older sidecars keep their defaults. An unknown film ID leaves
the original intact and reports an error.

Ordinary iPhones, iPad and the secure extension keep the shutter in device-relative
coordinates. The in-app Duo camera follows its native scene. Leaving the camera
restores the library or editor orientation policy.

On the flat, unfolded Duo display, the camera reuses the folded capture controls
and lens row as one measured group at the bottom, using the viewfinder side in
landscape. In tabletop mode the grip remains on the lower panel's right.
In folded portrait, the camera controls and film catalogue share a full-width
bottom panel below the upper system status region. Their contents scroll and
adapt to the available width; short control details follow content height.
On the inner display, the viewfinder fits the still-photo aspect ratio and stays centered; it may leave
margins rather than crop the framing to the shape of the screen. The controls
float above it. In inner landscape and tabletop, only the photographic canvas
extends behind the bottom system area; camera controls still respect it.
AVFoundation supplies separate, display-aware preview and capture angles;
a processed preview frame from the previous angle is discarded. The folded
and rear-selfie viewfinders and their development previews fill the outer display
with a center crop, including behind the system insets. The folded portrait
controls use the available width, while the status strip respects the system’s
occupied area as needed. This is presentation only: it doesn’t crop or rotate
the saved file. AVKit’s
direction coordinator identifies the physical rear camera facing an open
Duo's outer display. In this mode only, the live finder and film preview use
the still orientation with the relative display offset reversed. At shutter,
development latches the difference between the displayed and captured directions
so it matches the frozen preview. The app does not change the rotation or
mirroring of saved photos. On the outer rear-selfie screen, glyphs follow
the physical roll relative to UIKit; button positions and the viewfinder are
unchanged.
[Apple's iPhone Duo camera guidance](https://developer.apple.com/videos/play/tech-talks/111465/).

An active horizontal fold keeps the viewfinder, header and right-hand capture
group below the hinge. The settings strip sits to the left of the capture
group so its buttons do not overlap. The upper panel shows a vertical,
wallet-style stack of film sleeves. Drag vertically to browse; the stack
closes at rest and the selected sleeve lifts up and right. The lower film
button still opens the full catalogue. Unfolded landscape splits into two lanes: a larger 16:9 film stack on the left, and the
viewfinder with the capture grip at its bottom on the right. A shallow top/bottom
gap in this lane may use up to 4% center fill, with the development animation
using the same frame; other feeds still aspect-fit. The stack
uses more travel between films and opens deeper while moving. With approximate preview enabled,
browsing either stack previews the film nearest the active slot; releasing commits the
choice. The native and system previews don't scrub. No tabletop
print accessory is registered on the outer display; the system rear-camera
selfie handoff is separate.

For ordinary iPhones and the secure capture extension, the shutter latches
physical device pose. On iOS27+
AVFoundation resolves the sensor's rotation for that explicit pose independently
of the fixed camera canvas or host window. Earlier systems retain the capture
rotation coordinator. No captured pixels receive an ad-hoc import rotation.

Code/package checks cover the extension's orientation declaration, matching
25-film public catalogue, camera-canvas sizes under four host orientations,
camera-only policy acquisition/release, old/new sidecar compatibility, 105 recipe
combinations and four TIFF/EXIF orientation representations through the real
file reader and native engine. These are synthetic checks. They do not establish physical sensor
mounting, locked-host rotation, folded/unfolded handoff, RAW orientation or
pre-authentication capture on a phone. The existing startup limitation above
remains separate.

Camera diagnostics can be repeated with the checked-in runner after a Debug
simulator build. It deletes the previous report before launch, waits for the
selected diagnostic and checks its `passed` result:

```sh
DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer \
  ios/Silverphase/Tools/check-simulator.sh SIMULATOR_UDID /absolute/path/Silverphase.app --camera-look-regression
```

The same runner supports `--locked-camera-regression`,
`--camera-location-regression` and `--camera-exposure-regression`; their scopes
remain synthetic and do not grant real-camera/permission/export acceptance.

## Live film viewfinder

Settings → Camera → Live film preview and the six-dot camera controls share three
persisted modes. New/default selection is “流畅近似预览”. A one-time migration
also moves previously saved experimental native selections to approximate;
subsequent manual choices persist. An older explicit preview-off preference
remains off until changed. “系统取景（关闭效果）” uses
AVFoundation's ordinary preview. “原生引擎预览（实验）” retains the native rendering path for comparison.
These choices affect composition only; saved photos always use the native
recipe. The secure lock-screen extension still uses the system viewfinder.

Approximate mode is the recommended/default composition path. It bakes a 49³
scene-linear ProPhoto→Display-P3 film/paper table, with a logarithmic shaper from
0 to 16 linear units (toe 0.002), once per film. The engine's dedicated
`spk_render_color_samples` path excludes spatial/stochastic processing: adjacent
RGB lattice cells must never share DIR diffusion or scanner sharpening. Native
non-spatial colour interactions, scanner references and pointwise print EDR
remain active. Table permutation and chart shape must produce identical samples.

Video and the small six-intent meter use the same linear ProPhoto boundary as
native rendering. Exposure and family-specific approximate bloom happen before
the film table. Values above SDR white are retained by the shaper; they are not
clamped to 1 before film response. Scene reconstruction, grain, glare and
physical halation are not simulated. Diffusion stays enabled under reduced
power. Normal preview requests 960px/30Hz, reduced-power/serious thermal state
640px/20Hz; these are scheduling ceilings, not device frame-rate acceptance.
The viewfinder explicitly labels this mode “近似预览”.

Digital zoom keeps processing video throughout the ramp. Physical-lens and
portrait-mode switches freeze the currently displayed processed image, preserving
the selected preview mode. The freeze fades only after hardware settles and a
matching processed frame from the new input configuration is available; stale
frames from the previous configuration cannot release it. System preview and
processing-error fallback still use hardware readiness. Generation/lifetime
checks cover this handoff; real lens/portrait transitions require phone validation.

At most two tables are retained in LRU order. During an active capture, the
larger native baker/context/work buffers are released while those small owned
textures survive; returning to the same film does not recreate the engine or
rebake the table. Leaving capture, backgrounding or disabling preview releases
all preview resources. No original or material profile is changed.

Native mode uses the photo engine's metering, halation, spatial diffusion and
display transform, omitting grain and stochastic glare. Its current input is
8-bit BGRA SDR video, already exposed/tone-mapped by the camera ISP. The preview
therefore sets `halation_headroom_ev=0`: it does not infer another four stops of
scene energy from display highlights. This avoids exaggerated CineStill red
halos around broad clipped video highlights. Physical halation remains active;
material profiles, captured recipes and still-photo headroom are unchanged.
The name “原生引擎预览（实验）” describes the renderer, not RAW equivalence.
Core Image shares the file decoder's linear ProPhoto boundary. Consecutive frames
reuse the session, material setup, pipeline, input allocation and device pool;
`spk_replace_device_frame` invalidates all image-derived state, including the
meter. Recipe/dimension changes reopen the session. The input/meter stays at up to 1600px independently of the display tier.
This mode requests 640px/30Hz, or 480px/15Hz under reduced power via the dedicated
`spk_render_viewfinder` entry point, without the document preview-size floor.
It retains a short-lived owned negative instead of an mmap copy. When auto
exposure is off, unused whole-frame meter analysis is skipped. The earlier
384px/256px input reduction has been removed; the sensor/meter source remains
independent of the smaller display tier. With auto exposure off, system video
and RAW brightness may differ because their input scene estimates differ; the
menu describes this instead of calling it a matched RAW baseline. Actual rendering
may be slower: these are scheduling ceilings, not camera frame-rate promises.
Metering sees the full frame, with display cropping applied afterwards.

Both effect modes retain one latest input and one render in flight, drop stale
recipe/mode results, cancel when inactive and release work when leaving capture.
The shutter freezes the displayed processed image with owned immutable pixels.
Preview off/not ready falls back to the system preview. Failure shows
“原始取景 · 预览不可用” without blocking capture.

System-processed video differs from RAW, and low resolution changes spatial
detail. Neither mode is a final-print proof. Synthetic interleaved timings are
recorded with input, recipe, resolution and power/thermal context; they do not
establish actual camera frame rate or sustained thermal acceptance.

## Development exposure input report

In Debug builds only, a normal in-app RAW/ProRAW capture with film metering off,
flash off and portrait mode off writes one latest
`Documents/camera-exposure-report.json`. It pairs a recent pre-shutter video
buffer with the original RAW data. Both use the production linear ProPhoto
conversion; RAW uses the exact shared no-boost/no-local-tone-map preparation.
The report contains numerical luminance percentiles, relative EV by midtone
quantile, RAW baseline exposure, sensor ISO/time and frame age. It contains no
image pixels or GPS and does not apply a gain, alter the original/recipe or
store a camera calibration. Old video frames and differing aspect coverage are
flagged; nonuniform quantile ratios must not be treated as a constant exposure
shift. Near-shutter frames are not guaranteed simultaneous or registered.
The asynchronous utility task does not delay the shutter or photo save.
Production Release builds do not collect this report.

## Camera location and status

The preview status occupies its own row below the camera toolbar, outside the
full-bleed image, so it cannot sit under the return button on Duo or ordinary
phones. Camera layout UI tests exercise both device families and rotations.

Settings → 相机 → 记录拍摄位置 defaults on. The app requests When In Use
permission on entering capture (or explicitly enabling the switch), updates only
while the app camera is active, and stops/clears the fix when leaving, disabling
or backgrounding. It takes a valid location no older than 60 seconds at shutter
press; missing/denied permission or a missing fix never delays capture. Reduced
accuracy supplied by the user is respected. Coordinates/UTC timestamp/available
altitude are passed as AVCapture metadata, preserving RAW/HEIC/JPEG originals and
portrait-file metadata. Native exports retain or strip GPS according to the
existing metadata/location choices. Photos asset location is taken from the
finished file's GPS, including for RAW+finished pairs. Turning off capture
location affects future captures, not previously tagged photographs.

This initial location support is for the in-app camera. The secure lock-screen
extension does not request location or reuse a cached coordinate from the app;
its capture behavior is unchanged. No background tracking is enabled.

When process memory is tight, the camera temporarily uses the system
viewfinder and pauses a new shutter until the current automatic save drains.
The finder animation still does not wait for the full-resolution export; on
devices with enough available memory the second capture can proceed. Automatic
save does not silently lower the selected output resolution.

An in-app shutter requests a finite UIKit background assertion before capture.
Once sensor bytes arrive, the original and shutter-time recipe/output settings
are journaled before optional portrait rendering and library enrollment. If
the app goes Home or locks, the sensor and Metal renderer still stop; an
already-encoded image may finish its Photos transaction during the assertion.
Work that has not crossed the Photos submission boundary resumes on the next
foreground activation, including after a relaunch, with the frozen recipe and
output settings. System time limits, undelivered sensor data, or force-quit
mean an immediate background save cannot be guaranteed. If portrait blur is
interrupted the original is retained and its fallback is reported.

If saving fails, Photo Info shows the unfinished state and offers sharing of
the retained finished image when available. Only pre-submission memory or
cancellation errors receive bounded retries. A submitted Photos transaction
with an uncertain result is never automatically submitted again; check Photos
first to avoid a duplicate.

## Validation

Explicit Debug flags run diagnostics inside this app without a phone automation service:

- `--locked-camera-regression`: physical-pose normalization, phone/tablet/foldable camera-canvas invariance, camera-only orientation policy acquisition/release, legacy sidecars, effect snapshots and 105 film/meter/filter round trips, unknown-film rejection and actual native rendering of equivalent EXIF-tagged/physically rotated synthetic TIFF files. Writes `Documents/locked-camera-report.json`. It does not launch the lock-screen host or use a physical camera/RAW fixture.
- `--camera-exposure-regression`: synthetic Core Image encoded/linear input invariance and signed EV measurement; writes `Documents/camera-exposure-checks.json`. It does not calibrate the actual camera or collect RAW/video pairs.
- `--camera-location-regression`: synthetic freshness/permission-off snapshot policy, AVCapture GPS dictionary, hemisphere/UTC/altitude, JPEG/HEIC/TIFF round trips through native rendering and the production JPEG encoder, metadata stripping and Photos-coordinate parsing. Writes `Documents/camera-location-report.json`. It requests no real location or Photos access and does not prove device authorization, GPS acquisition, captured RAW metadata or the large-export memory gate.
- `--camera-save-recovery-regression`: configured memory budget, high- and low-headroom queue admission, bounded pre-write retries, durable Photos submission state, duplicate suppression, retained originals/output, background assertion completion/expiration, durable capture journal and serial foreground/relaunch recovery. Writes `Documents/camera-save-recovery-report.json`. It uses injected render/Photos callbacks, not a real sensor, device-memory stress or PhotoKit transaction.
- `--camera-look-regression`: native replacement argument/transaction/borrowed-buffer/result-lifetime checks; 18 film/meter video-vs-file comparisons and 18 alternating-source comparisons; native and approximate diffusion at normal/reduced sizes; orientation/mirroring, processed-frame ownership, default-mode migration with isolated preferences and cancellation/restart. Includes interleaved reopened/streaming render timings and warm approximate timings, with no performance assertion. Writes `Documents/camera-look-report.json`. It requests no camera or Photos access and does not establish camera-video/RAW equivalence, real-camera performance, lock-screen preview or thermal acceptance.
- `--flat-import-regression`: synthetic Photos-provider JPEG (sRGB/P3/Adobe RGB), HEIC and PNG import, names, linear grey, EXIF rotation, first editor preview and JPEG export dimensions/ICC; rejects invalid files and RAW-to-JPEG substitution, and writes `Documents/flat-import-report.json`. The report separately records `exportsValidated`; a simulator with insufficient reported process memory runs input checks but explicitly leaves export unverified. Add `--flat-import-large` for native 4032×3024 JPEG/HEIC render and JPEG export. Test images, imported copies and export directories are removed automatically. After copying the report to the host, launch `--clear-flat-import-regression` to delete the device report.
- `--smoke-test`: synthetic GPU, defaults, calibration, negative reuse, layout constraints, film gates, undo/reset, export decode/ICC/depth, TIFF previews and DI/LUT packaging; writes `Documents/smoke-report.json`.
- `--cinestill-regression`: focused synthetic CineStill 800T checks for shared catalogue, ISO 800, packaged cover, default highlight headroom and warm/fresh halation-preset agreement; writes `Documents/cinestill-report.json`. This does not claim full smoke, full-resolution export or phone acceptance.
- `--device-audit --audit-color`: authorised temporary `Documents/DeviceAuditInput.ARW`; working-pixel samples and resolved parameters for desktop comparison.
- `--device-audit --audit-mp=24`: cold/edit/stress timing and sampled memory/thermal state.
- `--device-audit --audit-jpeg`: priority JPG checks across P3/sRGB/Adobe RGB, actual 24/12/6MP, crop/long-edge, metadata and file decode; writes `Documents/device-jpeg-audit.json`.
- `--device-audit --audit-mp=24 --audit-export`: actual JPEG/TIFF/DI file sizes, dimensions, colour/depth and memory. Checks achieved pixel count, not only the requested option.
- `--device-audit --clear-device-audit`: deletes only that private diagnostic RAW. Diagnostic launches suppress idle locking; normal relaunch restores normal behaviour.

No simulator visual or phone automation service is required. Numerical, file and layout checks do not establish touch ergonomics or visual perfection. Desktop engine reference/parity policy remains unchanged; no material model or C++ pipeline change is part of this UI/settings/export work.

## Device memory capability

`Silverphase.entitlements` requests Apple's production Increased Memory Limit capability (not the debug-only entitlement). The generated project enables the matching capability. Use Xcode automatic signing with provisioning updates so the App ID/profile actually authorizes it; the manual signing helper refuses a stale profile that drops it. Device launches measured approximately3.52GB available before and6.42GB after, on the same12.13GB physical-memory Duo. These are current per-app budgets, not a promise that all physical RAM belongs to this process.

JPG exports explicitly request256-row bands from the engine's existing striped executor (its0 default still runs whole-plane) and use a256px comparison placeholder; they do not decode/render a second full-resolution before image. Their engine source, negative and pool are released before copying the owned output texture into a host image. Preview rendering/defaults remain unchanged. The smoke harness compares striped/whole-frame pixels both with and without grain.

Verified on Duo: native6336×9504 (60.2MP) RAW → JPG,33.0MB, about6.73s with thermal state normal; memory use depends on recipe/source and current system conditions. The device-only pool policy retires completed zero-reference reusable buffers≥64MB when at least4×the requested size, so small bands do not pin whole-plane allocations. Eight-MP real-RAW striped/whole comparisons passed bit-for-bit with grain on/off, including ownership and reuse-ratio checks. These results supersede the original conservative24MP-only configuration.

Manual-crash follow-up: the final visible-editor check used the actual failing68.2MB RAW with the user's3840px preview, sRGB, JPEG80 and batch scope. Three native6336×9504 files completed in about15.52s and the real activity sheet was presented. Whole-run25ms sampled peak including share presentation and preview recovery was4.63GB. Temporary RAW decoder objects now drain before film rendering; dead log-exposure/pre-shift grain planes are released at last use; each Metal colour conversion has its own autorelease pool. Normal exports keep bounded app-private last-export.json breadcrumbs (no pixels) including phase, options, destination and peak. No diagnostic Photos write or external share was executed.

Import and export now share a modal progress surface with real file counts/stages. It locks touch gestures, native navigation and model mutations only for long operations; ordinary adjustment previews remain interactive. Import stays locked across Photos-provider reads, file copying and the first usable preview; failures/empty results unlock and foregrounding resumes unfinished preview preparation. Export advances through render/colour/write and add-only Photos completion. Tests cover these transitions and reject repeated imports while a task owns the operation.

## Repository integration

The current global map is [ARCHITECTURE.md](../ARCHITECTURE.md); the
[documentation index](../docs/README.md) distinguishes active guides from
historical service/reference documents. Desktop half-frame pair documents remain
a desktop feature. Current import/export/preview behavior takes precedence over
older fixed-preview settings and earlier device-budget observations in the audit.

The [2026-10-28 integration report](../performance/VALIDATION-REPORT-2026-10-28.md)
records a fresh simulator build and desktop/native gates. Existing device results
above retain their original scope; this integration does not repeat phone,
Photos-write, external-sharing or signing/provisioning acceptance.

## Selective settings clipboard

Use “复制参数” on the current photo or its context menu to choose process groups
at copy time. Crop ratio is initially unchecked. When selected, it copies the numeric proportion only; orientation follows the target, preserving its crop centre, straighten, quarter turns and flips. Confirmed groups and the
source snapshot form the clipboard; cancelling keeps the previous clipboard.
“选择” starts empty multi-selection, while the context menu's “选择多张” starts
with that photo checked. Photo taps then change checkmarks while the orange
border continues to identify the preview. Select all applies to the visible
filter result. Paste applies directly to the selected photos without another
range sheet, keeps the selection, and supports one undo/redo for the whole batch,
even after changing the preview. Single-photo paste uses the same clipboard.

Under **Scan → Film Damage**, select dust and fibres, scan cleanliness, scratches or film advance independently. Pasting settings for an active effect gives each destination a fresh pattern that stays fixed in preview and export. Dust and scratches share that pattern; leave the group unchecked to keep a photo’s existing marks.

Only editable intent is copied: each target retains its own metadata, lens
calibration and As Shot decode, and refits scene placement. Photo edits are automatically saved in the local library; the clipboard and undo history remain transient.
The Debug `--clipboard-regression` flag writes `Documents/clipboard-report.json`
from synthetic in-memory photo states without importing personal images. The
focused UI test is `PhotoImportTests.testSelectiveCopyAndMultiPhotoPaste`.

## Local library

The library supports search, original-format and rating/flag filters, visible-result select all,
copy/paste edit groups, batch ratings/flags, selected-photo export and confirmed
app-only deletion. Selection and scroll/filter state survive returning from the
editor. Batch editing provides an explicit apply-to-batch sheet; ordinary slider
edits still affect the previewed photo until applied. Export from the library
fixes the range to the chosen IDs even when an export preset changes.

`Application Support/Silverphase/library.json` is an atomic, versioned manifest;
originals live beside it with unique relative filenames. Startup does not delete
this directory. Corrupt/unknown records fail visibly and remain intact. Deletion
commits the manifest before removing owned originals, leaving the system Photos
library and import sources untouched. Finished preview thumbnails are disposable
Caches data keyed to recipe/geometry/settings. Unrendered or changed edits fall back to source thumbnails rather than stale finished pictures. The gallery defaults to a dense square grid and remembers its thumbnail size and aspect options. RAW, ratings and flags appear as small badges;
the filename, original format and available EXIF are in the photo’s context menu
under Photo Info. Photo count and original-file size are in Settings. The native
top toolbar shows Import, Select and More. Camera uses the native bottom toolbar.
More contains thumbnail size and aspect options, filename search, original-format, star and flag
filters, Settings and About. In selection mode the toolbar
shows Done and Select All/Clear. Once photos are selected, the native bottom toolbar
adds Edit, Export and batch actions. Duo places that group below the selection
controls in its vertical system rail. Horizontal swipes select a range or
deselect it when starting on a selected photo. Vertical swipes scroll. The back chevron returns from single-photo editing to the viewer, or from a batch edit to the library. Undo history is limited to the current
process; library albums, cloud sync and cross-device transfer are not implemented.

Debug `--library-regression` writes `Documents/library-report.json` with isolated
synthetic state/disk checks. `--library-ui-regression` uses a dedicated synthetic
library across launches; `--reset-library-fixture` resets only that fixture.
The focused XCTest is
`PhotoImportTests.testLibrarySelectionEditingExportAndColdRestore`.

Export filenames use checkbox choices for the original filename, film, paper,
export date and sequence number, with a live preview from the first export
target. Choices follow the displayed order with underscores and retain at least
one component. Stored recipe compatibility is preserved; a custom legacy naming
rule stays active until the user changes a choice. Template syntax is internal.

## Darkroom imaging methods

In standard builds, open Darkroom → Imaging Process → Method for Optical Print
(the default), Digital Scan (Beta), or Direct Film Scan. Digital Scan is the
only experimental method. Direct Film Scan preserves the film's polarity.
Reversal films are always scanned directly without a method picker; the film
stock, not the input file format, determines polarity. Existing Cineon edits
remain readable and editable.

The optional `-xcconfig ios/Silverphase/Config/DigitalScanPreview.xcconfig`
adds a lab shortcut in the paper picker; it is not needed for the three
methods. It does not change the bundle ID. Keep it out of App Store archives.
