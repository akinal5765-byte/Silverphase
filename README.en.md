<p align="center">
  <img src="screenshots/app-icon.png" width="112" height="112" alt="Silverphase app icon">
</p>

<h1 align="center">Silverphase</h1>

<p align="center">
  <strong>Bring your photos into the darkroom.</strong><br>
  Native film and print simulation for macOS, iPhone, and iPad
</p>

<p align="center">
  <a href="README.md">简体中文</a> · English ·
  <a href="https://akinal5765-byte.github.io/Silverphase/site/en.html">Website</a> · <a href="#download">Download</a> · <a href="#also-by-the-author-layerlight">Layerlight</a> · <a href="#examples">Examples</a> · <a href="#film-cover-gallery">Film covers</a> · <a href="#editing-workflow">Workflow</a> ·
  <a href="#release-notes">Release notes</a> · <a href="docs/README.md">Documentation</a>
</p>

Silverphase is an **open-source, on-device darkroom** for **macOS, iPhone and iPad**.

**macOS 1.5.2 · iOS/iPadOS 1.5.4.** Both platforms add five experimental Negs cinema print stocks and improve RAW white-balance previews and brightness matching. The desktop editor appends dropped photos to the current sequence; the mobile camera has redesigned controls and an interactive status bar. [macOS 1.5.2](modern_UI/Spektrafilm/releases/1.5.2.md) · [iOS 1.5.4](ios/releases/1.5.4.md)

### Same negative, two papers

One Portra 400 negative, two simulated prints: **Portra Endura** and **Supra Endura**. The paper changes; the negative and print exposure setting stay fixed. The left column is Apple’s RAW preview with no film simulation; the bottom row shows the same detail in each version.

[![A lotus RAW reference, two simulated paper prints and matching detail crops](docs/showcase/01-paper-study.png)](docs/showcase/01-paper-study.png)

## Download

| Platform | Download | Requirements |
|---|---|---|
| macOS | [1.5.2 (build 13)](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.5.2) · Apple silicon DMG | macOS 15 or later |
| iPhone and iPad | [App Store](https://apps.apple.com/app/id6829987567) · [TestFlight beta](https://testflight.apple.com/join/uwY3ZYJp) | iOS or iPadOS 18 or later |

On macOS, check for updates in Settings → Software Update. The GitHub DMG uses an ad-hoc signature and has no Apple notarization. [Installation and checksum guide](docs/BINARY-RELEASES.md)

For iPhone and iPad, the App Store and TestFlight each show the version available through that channel.

## Also by the author: Layerlight

<table>
  <tr>
    <td width="112" align="center"><a href="https://apps.apple.com/app/id6756343255"><img src="screenshots/related-apps/layerlight-icon.png" width="96" height="96" alt="Layerlight app icon"></a></td>
    <td>
      <strong>Layerlight · Quick photo lighting for iPhone and iPad</strong><br>
      A separate, proprietary app by the same author. Free to download, with paid Pro features.
      <p>Adjust the light in an everyday photo in a few taps, then compare with the original. On compatible devices and systems, Photographic Styles editing is also available.</p>
      <a href="https://apps.apple.com/app/id6756343255"><strong>View on the App Store →</strong></a> · <a href="https://www.youtube.com/shorts/F1xEDz2V0ms">Watch the 27-second demo</a>
    </td>
  </tr>
</table>

Layerlight and its icon retain their separate rights and are outside Silverphase's open-source licences. See the [related-app artwork notice](screenshots/related-apps/README.md) for the icon's provenance.

## Examples

### After dark with 800T: sign halation, pavement grain

[![CineStill 800T storefront with native 1:1 crops of the glowing sign and grain on the pavement](docs/showcase/03-800t-night.png)](docs/showcase/03-800t-night.png)

CineStill 800T printed on Kodak Vision 2383, rendered at **7008 × 4672 px**. The sign and pavement details are direct 1:1 crops, with no enlargement or extra sharpening. Grain and halation are part of the simulation.

### Film dust and scratches · 1.4.6 experimental preview

Film damage is an experimental effect, separate from film grain. In macOS 1.4.6, Scan / Output has separate switches for dust and fibers and for scratches. Both are off by default. For public availability on iPhone and iPad, check the App Store.

The [324 screened masks](assets/film-damage/unified-20261205/manifest.json) combine approved masks from the original library with later batches. The library is included in macOS 1.4.6 and works offline.

**Same photograph, damage off and on.** Dust, fibers, and scratches are disabled on the left and enabled on the right. The stock, crop, and grain are identical. Look for the faint marks in the blue sky.

[![Red eaves under blue sky, with damage off on the left and enabled on the right](docs/site/gallery/film-damage-photo-compare.webp)](docs/site/gallery/film-damage-photo-compare.webp)

[Drag the comparison on the website](https://akinal5765-byte.github.io/Silverphase/site/en.html#film-damage)

**135 details on black.** Dust and fibers on the left, a scratch on the right. Two different 1,200 × 800 crops from a 6,000 × 4,000 test render show the details at 5× the scale of the full frame when displayed at the same width. This is a render, not a film scan.

[![Native 135 crops: dust and fibers at left and a longer horizontal scratch at right](docs/site/gallery/film-damage-black-compare.webp)](docs/site/gallery/film-damage-black-compare.webp)

[View the full 135 test frame](docs/site/gallery/film-damage-black-effect.webp) · [Image and recipe notes](docs/showcase/README.md#film-damage-preview)

**A closer look at individual marks.** Six examples each of dust and debris, hair and fibers, and transport scratches from the earlier Mac experimental library. These examples are enlarged to show shape and texture, not their scale or brightness in a finished photograph. They do not show the full screened set.

[![Eighteen film damage mask examples, grouped into dust and debris, hair and fibers, and transport scratches](docs/showcase/05-film-damage-material-study.webp)](docs/showcase/05-film-damage-material-study.webp)

<details>
<summary>See three film studies, a 135 film edge and stock-library artwork</summary>

**Three scenes, three stocks.** A Portra 400 lotus, an Acros II white bird and a CineStill 800T storefront. Each has its own recipe; these are examples, not a controlled comparison.

[![Three film studies rendered in Silverphase: Portra 400, Acros II and CineStill 800T](docs/showcase/02-film-studies.png)](docs/showcase/02-film-studies.png)

**Beyond the frame.** Silverphase renders the perforations, edge markings and frame number in this 135 film edge. The four covers beside the strip are archived designs; the gallery below shows the redesign.

[![Silverphase-rendered 135 film edge and four in-app stock covers](docs/showcase/04-film-edge-covers.png)](docs/showcase/04-film-edge-covers.png)

</details>

Showcase cards 01–04 are each **2560 × 1600 (16:10)**; click to see it at full size. These are simulated prints, not scans of physical prints. The original RAW files are not distributed. [Recipes, photo sources and artwork rights](docs/showcase/README.md) · [Archived desktop UI captures](screenshots/current/README.md) · [Archived iPhone layouts](screenshots/ios/2026-11-02/README.md)

## Film cover gallery

Eight covers from the redesigned Silverphase stock library, from daylight and tungsten color stocks to black-and-white. These are Silverphase illustrations, not scans of retail packaging. Click a card to see it at full size.

<table>
  <tr>
    <td width="25%" align="center"><a href="docs/site/covers/portra-400.webp"><img src="docs/site/covers/portra-400.webp" width="220" alt="Kodak Portra 400"></a><br><sub>Kodak Portra 400</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/reala-100.webp"><img src="docs/site/covers/reala-100.webp" width="220" alt="Fujifilm Reala 100"></a><br><sub>Fujifilm Reala 100</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/cinestill-800t.webp"><img src="docs/site/covers/cinestill-800t.webp" width="220" alt="CineStill 800T"></a><br><sub>CineStill 800T</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/hp5-plus.webp"><img src="docs/site/covers/hp5-plus.webp" width="220" alt="Ilford HP5 Plus"></a><br><sub>Ilford HP5 Plus</sub></td>
  </tr>
  <tr>
    <td width="25%" align="center"><a href="docs/site/covers/eterna-500.webp"><img src="docs/site/covers/eterna-500.webp" width="220" alt="Fujifilm Eterna 500"></a><br><sub>Fujifilm Eterna 500</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/pro-160ns.webp"><img src="docs/site/covers/pro-160ns.webp" width="220" alt="Fujifilm Pro 160NS"></a><br><sub>Fujifilm Pro 160NS</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/vision3-250d.webp"><img src="docs/site/covers/vision3-250d.webp" width="220" alt="Kodak Vision3 250D"></a><br><sub>Kodak Vision3 250D</sub></td>
    <td width="25%" align="center"><a href="docs/site/covers/acros-ii.webp"><img src="docs/site/covers/acros-ii.webp" width="220" alt="Fujifilm Acros II"></a><br><sub>Fujifilm Acros II</sub></td>
  </tr>
</table>

## Editing workflow

Open a rendered image or an original RAW file supported by the Apple system decoder. On iPhone and iPad you can also import from Photos or use the in-app camera.

| Editing tool | What it does |
|---|---|
| **Capture** | Set metering and exposure. With supported RAW files, you can also match camera-preview brightness and adjust white balance. |
| **Film** | Choose a stock, film format and simulation strength, and adjust how the negative develops. |
| **Darkroom** | Use **Optical Print** for paper and filtration. **Digital Scan (Beta)** converts a negative to a positive without paper. **Direct Film Scan** preserves polarity: a negative stays negative. Reversal stocks always use direct scanning. |
| **Grading** | Adjust the finished image with eight-band HSL, shadow/midtone/highlight wheels, Vibrance and Saturation. Cineon DI bypasses this step. |
| **Film Appearance / Crop** | Set the film edge or crop the composition; cropping is not a scan stage. |

Export a JPEG, 8-bit PNG or 16-bit TIFF. For grading elsewhere, a Cineon DI package contains a 16-bit log TIFF plus ProPhoto RGB and Rec.709 viewing LUTs. [Export and DI guide](modern_UI/Spektrafilm/README.en.md#images-and-output)

The public catalog includes 25 standard film profiles, 52 experimental camera films (29 Fotufilm, 23 Negs) and 14 print materials (7 papers, 2 Kodak print films and 5 experimental Negs print films). Find the new prints under Optical Print → Paper → Experimental. Default pairings are unchanged. [Material catalog](modern_UI/Spektrafilm/Spektrafilm/Resources/StockCatalog.json) · [Experimental profile provenance and scope](license/DATA-SOURCES.md#experimental-fotufilm-profiles) · [Cover prompts and provenance](modern_UI/design/film-artwork/README.md)

### Keep the film texture without the color

Already happy with the colors, and just want a little grain, halation, or a film border? Turn off **Film Colour** in the editor’s **Film** panel. Silverphase skips the film and paper color rendering, while you can still adjust grain, halation, and the border independently. On iPhone and iPad, you can also choose **No Film Colour** in the film picker.

## Platform features

### macOS

Work with folders, soft-proof images, and create two-photo half-frame compositions. Simulation Size lets you set the long edge after cropping so grain and halation are generated at the target size. Lightroom Classic can hand off a single JPEG or TIFF copy, and Save writes the full-resolution result back to that copy. The input retains Lightroom’s tone rendering. [macOS guide](modern_UI/Spektrafilm/README.en.md) · [Lightroom Classic workflow](docs/LIGHTROOM-CLASSIC.en.md)

### iPhone and iPad

Import from Photos or Files, or use the in-app camera. The editor has a local library, ratings and flags, batch editing and export, and layouts for conventional iPhones, iPhone Duo, and iPad. Aperture priority supports hardware variable aperture on compatible capture formats, including on iPhone 18 Pro. [iOS guide](ios/README.md) · [Controls and device limitations](ios/CONTROL-AUDIT.en.md) · [Real-photo screenshots](screenshots/ios/2026-11-27/README.md)

## Release notes

The [1.5.0 release notes](docs/development/RELEASE-1.5.0.md#english) covers the darkroom, grading, edit presets, Apple RAW 9 requirements and mobile changes. The table distinguishes published releases and source milestones; see [Download](#download) for available builds.

| Version | Platform | Build | Highlights | Details |
|---|---|---:|---|---|
| 1.5.4 | iOS / iPadOS | 33 | Redesigned camera controls and status bar, refined Duo layouts, experimental Negs cinema prints, and improved RAW white-balance previews and brightness matching. | [Release notes](ios/releases/1.5.4.md) |
| 1.5.2 | macOS | 13 | Append dropped photos, improved RAW white-balance previews and brightness matching fixes, five experimental Negs cinema prints. | [Release notes](modern_UI/Spektrafilm/releases/1.5.2.md) |
| 1.5.3 | iOS / iPadOS | 32 | Camera auto-save, memory management, foreground recovery and recovery of interrupted saves. | [Release notes](ios/releases/1.5.3.md) |
| 1.5.2 | iOS / iPadOS | 31 | Added 23 experimental Negs films; fixed a launch crash on older iOS versions. | [Release notes](ios/releases/1.5.2.md) |
| 1.5.1 | macOS | 12 | Added 23 experimental Negs films and cover artwork; improved RAW decoder compatibility. | [Release notes](modern_UI/Spektrafilm/releases/1.5.1.md) |
| 1.5.1 | iOS / iPadOS | 30 | Optional Iris icon, capture aspect ratios, faster shutter response, background gallery development and stability fixes. | [Release notes](ios/releases/1.5.1.md) · [Store status](ios/APP-STORE.md#ios-151-build-30) |
| 1.5.0 | macOS | 11 | Three darkroom methods, HSL, three-way color grading, edit presets, supported Apple RAW 9; corrected DNG downsampling. | [Release notes](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.5.0) |
| 1.5.0 | iOS / iPadOS | 29 | Shared darkroom and grading, RAW 9, named presets, hardware variable aperture, bug fixes and stability improvements. | [Source milestone](https://github.com/akinal5765-byte/Silverphase/commit/bb0eec7fcef9efee84dcf67bc352f3b837c89314) · [Store status](ios/APP-STORE.md#ios-150-build-29) |
| 1.4.6 | macOS | 9 | Experimental film damage, with separate controls for dust and fibers and for film-transport scratches. | [Release notes](https://github.com/akinal5765-byte/Silverphase/releases/tag/macos-v1.4.6) |
| 1.4.5 | macOS | 8 | Eight interface languages, selective copying of edits, and optional film color. | [Notes](modern_UI/Spektrafilm/releases/1.4.5.md) |
| 1.4.5 | iOS / iPadOS | 13 | Eight interface languages, selective copying of edits, and swipe-to-switch film and paper on standard iPhones. | [Notes](ios/releases/1.4.5.md) · [Store status](ios/APP-STORE.md#ios-145-build-13) |
| 1.4.0 | macOS | 7 | New film covers, custom film-edge text, and gentler export gamut compression. | [Notes](modern_UI/Spektrafilm/releases/1.4.0.md) · [Upgrade guide](docs/MACOS-IDENTITY-UPGRADE.md) |
| 1.4.0 | iOS / iPadOS | 12 | Dedicated viewer, original comparison, format filters, large-library improvements, and Duo waist-level film browsing. | [Notes](ios/releases/1.4.0.md) |
| 1.3.1 | macOS | 6 | Metering and exposure moved to Film; Fotufilm covers and badges were completed, and DIR was refined on selected profiles. | [Source notes](modern_UI/Spektrafilm/releases/1.3.1.md) |
| 1.3.1 | iOS / iPadOS | 11 | Same metering, film-exposure, and Fotufilm updates. | [Source notes](ios/releases/1.3.1.md) |
| 1.3.0 | macOS | 5 | Pre-film controls, camera-preview brightness matching, XMP star ratings, and shared engine updates. | [Notes and 5219 validation](modern_UI/Spektrafilm/releases/1.3.0.md) |
| 1.3.0 | iOS / iPadOS | 10 | Pre-film controls, camera brightness matching, XMP star ratings, and 29 experimental film stocks. | [Source notes](ios/releases/1.3.0.md) |

[All GitHub releases](https://github.com/akinal5765-byte/Silverphase/releases) · [Downloads and distribution channels](docs/BINARY-RELEASES.md).

## Documentation and builds

Both hosts use SwiftUI and a shared C++20/Metal engine. Python is used by development scripts. Image processing runs on the device.

```sh
git clone https://github.com/akinal5765-byte/Silverphase.git
cd Silverphase
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer

SILVERPHASE_LOCAL_MATERIALS=0 engine/build.sh bundle
SILVERPHASE_LOCAL_MATERIALS=0 xcodebuild \
  -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
  -scheme Spektrafilm -configuration Debug -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Silverphase.app
```

See the [iOS guide](ios/README.md) for the project, device signing, and simulator builds. For architecture and verification, see the [documentation index](docs/README.md), [shared engine architecture](ARCHITECTURE.md), and [validation guide](modern_UI/Spektrafilm/VALIDATION.en.md). Report issues on [GitHub](https://github.com/akinal5765-byte/Silverphase/issues) or see the [contribution guide](CONTRIBUTING.md).

## Acknowledgements and licences

- [spektrafilm](https://github.com/andreavolpato/spektrafilm) · Thank you to Andrea Volpato for the physical model of film exposure, development, and printing, and the original measured film and paper data.
- [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) · Thank you to Hanze Qiu for bringing the spektrafilm model into an interactive film simulation tool. Silverphase is an independent derivative of SpektraLab.
- [Negs](https://github.com/noahhaasis/negs) · Thank you to Noah Haasis for Negs and to [yosoyelchris](https://github.com/yosoyelchris) for contributing pre-film controls and camera brightness matching. Thank you to MUAStudio’s [Fotufilm](https://fotufilm.com) for the original experimental film profiles.

[Licences and credits](LICENSES.md) · [Material data sources](license/DATA-SOURCES.md)

<details>
<summary>What Silverphase 1.3.0 draws on from Negs</summary>

- **Pre-film controls and camera brightness matching** · We drew on Negs’s tone, detail, and color adjustments and its use of the camera preview to fit each RAW file’s starting exposure. [Negs Prep](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/prep.md) · [Negs credits](https://github.com/noahhaasis/negs#credits)
- **Simulation Size and star ratings in exports** · We drew on Negs’s pre-film linear resampling and the practice of writing photo ratings to `xmp:Rating` in finished exports. [Negs Image Size](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/image-size.md) · [Negs library and export features](https://github.com/noahhaasis/negs#a-darkroom-in-a-window)
- **23 Negs experimental camera films** · 16 negatives and 7 slides prepared from manufacturer datasheets. Both apps mark them with a Negs badge in Experimental. [Source and port scope](engine/resources_product/NEGS-PROFILES-NOTICE.md)
- **29 experimental film profiles** · We adopted Negs’s conversions of MUAStudio’s [Fotufilm](https://fotufilm.com) profiles and selected development and print parameters. [Profile sources and licensing](license/DATA-SOURCES.md#experimental-fotufilm-profiles) · [Pinned source and file provenance](engine/resources_product/UPSTREAM.json)
- **Shared engine calibration** · We drew on Negs’s implementation of the experimental Spektrafilm model for DIR saturation, Hanatos spectral-window normalization, and the neutral print filter solver. [DIR](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-model/src/couplers.rs) · [Spectral adaptation](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-core/src/spectral_service.rs) · [Print balance](https://github.com/noahhaasis/negs/blob/97d63aaebca9654b041211dea9eebd55dd12b878/crates/spektrafilm-core/src/print_balance.rs)
- **Stage-by-stage validation** · Negs’s verification approach informed Silverphase’s own Kodak 5219 checks for negative density, grain, and measured spectral patches. [Negs validation report](https://github.com/noahhaasis/negs/blob/479a5674bb9d43af5c08fbd7307b367bec7bf10b/docs/gpu-vs-cpu-quality.md) · [Silverphase’s 5219 checks](modern_UI/Spektrafilm/VALIDATION.md#5219-底片与光谱色样)

</details>

## Buy me a coffee

Have a feature idea or feedback? Let me know in [GitHub Issues](https://github.com/akinal5765-byte/Silverphase/issues). · [Support on the website](https://akinal5765-byte.github.io/Silverphase/site/en.html#support)

<a href="docs/site/support/coffee.png"><img src="docs/site/support/coffee.png" width="640" height="400" alt="Silverphase support QR codes: WeChat Pay and Alipay. Open for the full-size image."></a>
