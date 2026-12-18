# Scanner and darkroom validation tools

These are offline measurements for research, not an app effect. Start at the
repository root with Python 3 and NumPy; no Metal, photos, network access or
scanner data are needed for the example:

```sh
python3 engine/tests/scanner_lab/validate.py demo
python3 -m unittest discover -s engine/tests/scanner_lab
```

[Why these checks exist / 实验结论](../../../performance/DIGITAL-SCAN-RESEARCH-ARCHIVE.md).
For real engine parity, use the [native matched-input harness](../../../modern_UI/Spektrafilm/VALIDATION.en.md#matched-raw-ab-and-exact-pixel-parity)
instead. A sampled perceptual distance is not pixel equality.

## Choose a measurement

`validate.py --help` lists the commands. Each JSON command takes a **single
section** of [synthetic.json](synthetic.json), not the envelope used by `demo`.
It reads that local file and writes only numeric results and labels to stdout.
Use separate, non-identifying IDs; keep real data, photographs and reports out
of Git. The fixture is hand-written arithmetic, not fitted device data. Missing inputs fail rather than substituting a fixture.
A successful demo is **synthetic-only** and is never a real-photo or Metal pass.

| Command | Input | What it measures |
|---|---|---|
| `readout input.json` | `base`: base density per wavelength; `dye`: wavelength × 3 dye absorption; `response`: channel × wavelength; `layers`: one CMY triple per patch. All share one spectral grid. | Converts density to transmission, integrates effective response **before** taking a logarithm, normalizes each channel by the same clear processed base. `response` includes illuminant, detector, optics and wavelength integration weights. No sensor noise, flare, ADC or negative-to-positive transform. Not a device profile. |
| `scope input.json` | `frames`, each with unique `id`, `roll`, lighting `group`, `n` (count of eligible near-neutral samples), `move` (suggested warmth, tint and exposure EV). Supply frames of one film stock per run. | Compares roll and within-roll group medians of previously estimated frame corrections. Each qualifying frame gets one colour vote; fewer than 64 samples abstain, not a vote for neutral. Exposure is separate and includes every frame. Returns vote counts so zero evidence and a neutral recommendation are distinguishable. |
| `holdout input.json` | `frames`, each with unique `id`, independent `source`, registered patch arrays `n` and `f` (input and target **Oklab × 100**, rows L,a,b), and `hold` (boolean scoring mask). At least two sources. | Holds out **all frames of one source**. Fits signed a,b change from the input alone with a fixed ridge penalty of 0.004 and equal weight per source and per frame within each source. Scores marked patches: mean Euclidean a,b residual per frame, then the median of frame means. Includes identity (do nothing), matrix, tone, interaction and quadratic controls. Does not predict lightness. |
| `compare-srgb16 a.npy b.npy [--stride 4]` | Matched, oriented, opaque H×W×3/4 NumPy arrays of **encoded sRGB** uint16. Register/crop both frames identically first. Raw ProPhoto, P3, linear RGB and unconverted ICC-encoded files are not valid inputs. | Samples the same grid from the top left, converts to Oklab × 100, reports mean/P95 distance, mean absolute lightness and mean chromatic-plane distance. `--stride 1` uses all pixels; the exact P95 allocates one double per sampled pixel plus a working band. |

For example, extract the synthetic input section and repeat the published
calculation without creating a private manifest:

```sh
D=engine/tests/scanner_lab
python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["readout"]))' "$D/synthetic.json" | python3 "$D/validate.py" readout /dev/stdin
```

The blank returns zero within floating-point tolerance. For the second patch,
channels 1 and 3 read 0.25 and 0.5 density; the mixed middle channel reads
about 0.645, **not** the arithmetic mean of 1 and 0.5.

A store, scan session or software pipeline may be the unit of independence.
Label accordingly; a filename is not a source. Split spatial blocks, not
overlapping patch centres, when setting `hold`. Training uses all rows of
other sources, only marked rows are scored on the held-out source. The
median across frames is descriptive, not a source-balanced confidence interval.
A low error does not tell us which device produced a finished scan.
