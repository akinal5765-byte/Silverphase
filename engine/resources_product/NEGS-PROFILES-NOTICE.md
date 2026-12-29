# Experimental camera films prepared by Negs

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
Without stock-specific artwork the apps use their existing placeholder, not
another emulsion’s packaging. Source hashes and transformed-file hashes are in
`UPSTREAM.json`; the import can be reproduced with `engine/tools/import_negs_stocks.py`.
