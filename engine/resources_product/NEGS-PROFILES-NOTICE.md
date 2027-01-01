# Experimental materials prepared by Negs

## Camera films

23 colour camera-film profiles (16 negatives and 7 slides) prepared by **Noah Haasis**
for [Negs](https://github.com/noahhaasis/negs/tree/9a96e5cc2621554efca6f4331a9ac3638e301e2b/data/profile-sources), using Andrea Volpato’s **spektrafilm** profile-creation method and, for negatives, its generic dye spectra. The measured data are credited to their respective manufacturers in each profile. These are datasheet fits, not manufacturer-endorsed simulations.

The profiles, neutral-print and DIR calibration data and our adaptations remain
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Each JSON retains the original
copyright, citation, datasheet and modification history. See the pinned
[upstream changelog](https://github.com/noahhaasis/negs/blob/9a96e5cc2621554efca6f4331a9ac3638e301e2b/data/CHANGELOG.txt).
No Negs application code or marketing artwork was imported.

Silverphase adds stable IDs ending in `_negs`, box-speed metadata, a source badge, the
effective upstream DIR matrix and its existing Negs-compatible saturation model.
We retain the upstream spectral samples, density curves, Hanatos window, target print
and eight common colour-paper calibrations (TH-KG3). Reversal films use direct scanning.
Silverphase supplies the rest of the rendering pipeline, including its own grain,
halation and scanner; pixel-for-pixel equivalence to Negs is not claimed.

These are distinct from the existing Fotufilm adaptations. No papers, unpublished
recipes or additional developer-specific variant of Tri-X 400 were imported.

## Experimental cinema print films

**Noah Haasis** prepared Fujifilm Eterna-CP 3513DI, 3514DI, 3521XD and 3523XD
and Agfa Print CP30 in [Negs](https://github.com/noahhaasis/negs/tree/1eeef5410c3150cf0e1877e42bbb5588f04a8adc/data/profile-sources)
using **Andrea Volpato**’s spektrafilm method. Measurement data © FUJIFILM
Corporation and Agfa-Gevaert N.V. / AG respectively. The profiles, filter
data and adaptations remain [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
Each profile retains the datasheet citation, copyright, method and fit exceptions.
See the [change record](https://github.com/noahhaasis/negs/blob/1eeef5410c3150cf0e1877e42bbb5588f04a8adc/data/CHANGELOG.txt).
No brochures, logos or packaging were copied. The covers are original illustrations.

Silverphase adds the ID suffix and display attribution. It preserves the fitted
print spectra and curves, including their existing unit-exposure normalization
through Vision3 250D midscale density under TH-KG3 at C0 M50 Y50. This reference
sets no camera pairing. These are film-supported printing materials viewed under
K75P. The experimental camera negatives retain their original targets.
There is no calibrated highlight expansion or preview LUT for these prints.

For each print, Silverphase maps the Negs TH-KG3 database to 48 public colour
negatives, including alternate IDs. The CineStill 800T alias uses its Vision3
500T parent. The host patch solver holds cyan fixed and balances linear RGB
at 0.184 grey. Of 240 colour pairs, 58 use the refined pack because mean
imbalance also fell on both the seven-step ramp and six half-stop holdouts.
The others keep the mapped source pack. For nine flat silver negatives with
no matching source row, Double-X supplies a starting estimate and the solver
computes each pack. This calibration uses uniform patches without grain or
glare and does not establish agreement with a physical print or a GPU render.

Reproduce from a clean Negs checkout at the print revision above with Python
3.11+ and a C++20 compiler. Use the earlier camera revision without --prints
only for the camera import. Input and output hashes are in UPSTREAM.json.

    python3 engine/tools/import_negs_stocks.py --prints /path/to/negs
    python3 modern_UI/Spektrafilm/Tools/gen-catalog.py
    python3 engine/tests/negs_prints.py

On macOS, after building the dylib and staging matching public resources, add
`--metal modern_UI/Spektrafilm/Spektrafilm/Resources` to the last command
to check the native optical route, filter lookup and cached reprints.
