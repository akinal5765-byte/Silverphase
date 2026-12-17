"""Compare the isolated virtual-negative experiment against the ordinary Metal engine.

Build with engine/build.sh dylib and engine/build.sh virtual-scan. Optional
--baseline points at a *separate* directory with the original dylib and
resources/ pair. Nothing is read from a photo library or written beside a photo.
"""
import argparse
import json
import shutil
from contextlib import ExitStack
from pathlib import Path
import tempfile

import numpy as np

from digital_scan import colour_ramps, paper_independence, scan_contract, settings
from spk_ctypes import ENGINE, Engine, EngineError

STUDY = ENGINE / 'build/virtual-scan'
LIB = 'libspektrafilm_engine.dylib'
STOCKS = ('kodak_portra_400', 'kodak_gold_200', 'fujifilm_pro_400h',
          'kodak_ektar_100', 'kodak_vision3_500t')
SPECIAL = {'harman_phoenix_200_fotufilm', 'lomography_lomochrome_metropolis_fotufilm',
           'lomography_lomochrome_turquoise_fotufilm'}
Y = np.array([.2126, .7152, .0722])
OPTIONS = settings | dict(digital_scan=True, output_cctf_encoding=False,
                          lens_blur_um=0, scanner_lens_blur=0, film_format_mm=200)


def render(engine, source, recipe):
    with engine.open(np.ascontiguousarray(source, np.float32), recipe) as session:
        return session.render('full')[0]


def oklab(rgb):
    """Ottosson's linear sRGB / D65 matrices; rows are red, green, blue."""
    lms = rgb @ np.array([[.4122214708, .2119034982, .0883024619],
                          [.5363325363, .6806995451, .2817188376],
                          [.0514459929, .1073969566, .6299787005]])
    return np.cbrt(lms) @ np.array([[.2104542553, 1.9779984950, .0259040371],
                                   [.7936177850, -2.4285922050, .7827717662],
                                   [-.0040720468, .4505937099, -.8086757660]])


def probe_grid():
    """None of these radii/angles were used in the fit. Extend beyond its gamut."""
    radii = np.array([.09, .19, .28, .41, .59, .79, 1.05, 1.25, 1.53, 1.95])
    angles = np.arange(113)[:, None] * 2*np.pi/113 + .037 + np.arange(3) * 2*np.pi/3
    ratios = (10 ** (.58 * radii[:, None, None] * np.cos(angles))).reshape(-1, 3)
    ratios /= ratios.mean(axis=1, keepdims=True)
    return ratios[:, None, :] * (.184 * np.exp2(np.arange(-4, 6.1, .25)))[None, :, None]


def measure(chart, rgb):
    # Compare to a synthetic reference, not a physical scanner or a paper.
    def hue(x):
        lab = oklab(x)
        return np.degrees(np.arctan2(lab[..., 2], lab[..., 1]))

    errors = np.abs((hue(rgb) - hue(chart) + 180) % 360 - 180)
    mid, high = errors[:, 12:25], errors[:, 25:33]  # [-1, 2], (2, 4] EV
    dy = np.diff(rgb @ Y, axis=1)
    return mid.mean(), np.percentile(mid, 95), high.mean(), np.count_nonzero(dy < 0), dy.min()


def readout(engine, chart, stock):
    # Five rows of exposure sequences per raster row. Sample the centre
    # of each patch to keep the spatial DIR effect away from the probe.
    packed = chart.reshape(-1, 5 * chart.shape[1], 3)
    pixels = render(engine, packed.repeat(6, 0).repeat(6, 1), OPTIONS | dict(film_stock=stock))
    return pixels[3::6, 3::6, :3].astype(float).reshape(chart.shape) / 65535


def public_pair(library, resources, root):
    # Identical public product overlays in disposable directories; neither
    # staged app resources nor the original comparison tree are modified.
    product = ENGINE / 'resources_product'
    shutil.copytree(resources, root)
    shutil.copytree(product / 'profiles', root / 'profiles', dirs_exist_ok=True)
    shutil.copy(product / 'paper_grades.json', root)
    return Engine(library, root)


def negatives(root):
    info = {}
    for path in sorted((root / 'profiles').glob('*.json')):
        item = json.loads(path.read_text())
        stock = item['info']
        if stock.get('stage') == 'filming' and stock.get('type') == 'negative':
            info[path.stem] = stock.get('channel_model') == 'bw'
        elif path.stem == 'cinestill_800t' and item.get('derived_from') == 'kodak_vision3_500t':
            info[path.stem] = False
    assert (set(STOCKS) | SPECIAL) <= info.keys()
    return info


def holdout(ordinary, study, baseline, catalogue):
    chart = probe_grid()
    print('stock / mid mean, mid p95, highlight mean (degrees), reversals, minimum dY')
    looks, totals = [], []
    for stock, mono in catalogue.items():
        old, new = [readout(e, chart, stock) for e in (ordinary, study)]
        if baseline:
            np.testing.assert_array_equal(old, readout(baseline, chart, stock), err_msg=stock)
        if mono or stock in SPECIAL:
            np.testing.assert_array_equal(old, new, err_msg=stock)
            print(f'{stock}: unchanged, {np.count_nonzero(np.diff(old @ Y, axis=1) < 0)} reversals')
            continue
        before, after = measure(chart, old), measure(chart, new)
        for name, metrics in (('base', before), ('test', after)):
            print(f'{stock:38} {name} %6.3f %6.3f %6.3f %5d %+.6f' % metrics, flush=True)
        assert all(a < b for a, b in zip(after[:3], before[:3])), stock
        assert after[3] == 0, (stock, 'reversed tone', after)
        totals.append([before, after])
        if stock in STOCKS:
            looks.append(oklab(new[:, 12:25]))
    # Distinguish the five outputs on colour, not just the neutral curve.
    assert len(looks) == len(STOCKS)
    for i, a in enumerate(looks):
        for b in looks[:i]:
            assert np.mean(np.linalg.norm((a-b)[..., 1:], axis=-1)) > .001
    print(len(catalogue), 'negative entries /', len(totals), 'adjusted')
    print('equal-stock means, reversals summed, worst dY:')
    for rows in np.array(totals).transpose(1, 0, 2):
        print(np.round(rows[:, :3].mean(axis=0), 4), int(rows[:, 3].sum()), rows[:, 4].min())


def untouched(ordinary, study, baseline):
    rng = np.random.default_rng(17)
    source = rng.uniform(.005, 1.2, (96, 144, 3)).astype(np.float32)
    for control in [dict(digital_scan=False, extended_dynamic_range=False),
                    dict(digital_scan=False, extended_dynamic_range=True),
                    dict(scan_film=True), dict(digital_intermediate=True),
                    dict(digital_intermediate=True, digital_intermediate_blue_compensation=True),
                    dict(film_stock='fujifilm_provia_100f', scan_film=True),
                    dict(film_strength=0, film_match_ev=1, halation_active=True)]:
        options = settings | dict(digital_scan=True) | control
        expected = render(ordinary, source, options)
        for other in (study, baseline):
            if other:
                np.testing.assert_array_equal(expected, render(other, source, options), err_msg=str(control))
    with study.open(source, OPTIONS) as session:
        original = session.render('full')[0].copy()
        for key in ('scan_exposure_ev', 'scan_softness', 'scan_contrast', 'scan_warmth', 'scan_tint'):
            session.set_params({key: 1 if key == 'scan_exposure_ev' else 30})
            changed, report = session.render('full', reprint=True)
            assert report.negative_was_cached and not np.array_equal(original, changed), key
            session.set_params({key: 0})
            restored, report = session.render('full', reprint=True)
            assert report.negative_was_cached, key
            np.testing.assert_array_equal(original, restored)
    print('Optical/EDR, direct scan, Cineon, reversal, zero mix parity and reprints PASS')


def check_pairing():
    # A regular kernel expects a shorter payload. A mixed pair must fail by
    # kernel name rather than silently rendering with the wrong study data.
    for lib, root, name in ((ENGINE / 'build', STUDY, 'spk_digital_scan'),
                            (STUDY, ENGINE, 'spk_virtual_scan')):
        try:
            with Engine(lib / LIB, root / 'resources') as mixed:
                render(mixed, np.full((32, 48, 3), .18), OPTIONS)
        except EngineError as error:
            assert name in str(error), error
        else:
            raise AssertionError('unexpectedly rendered with mismatched metallib')
    print('Crossed engine/Metal pairs rejected by name PASS')


def proofs(ordinary, study, folder):
    """Opt-in visible A/B sheets using locally bundled scikit-image samples."""
    from skimage import data
    from PIL import Image, ImageDraw, ImageFont
    folder.mkdir()  # never overwrite an earlier comparison
    sources = []
    for sample in ('astronaut.png', 'coffee.png', 'chelsea.png', 'rocket.jpg'):
        # Do not invoke a downloader or access the user's photo library.
        with Image.open(Path(data.__file__).parent / sample) as image:
            sources.append(np.asarray(image.convert('RGB')))
    width = max(source.shape[1] for source in sources)
    height = sum(source.shape[0] + 12 for source in sources)
    titles = ['sRGB source', 'Supra Endura + EDR', 'Lab 16 digital', 'Study / virtual negative']
    font = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 20)
    for ev in (0, 1.5):
        recipe = settings | dict(input_cctf_decoding=True, exposure_compensation_ev=ev)
        sheet = Image.new('RGB', (4*(width+12)+12, height+48), (245, 245, 245))
        draw = ImageDraw.Draw(sheet)
        for i, title in enumerate(titles):
            draw.text((12+i*(width+12), 9), title, fill=(35, 35, 35), font=font)
        y = 36
        for source in sources:
            versions = [source]
            for engine, digital in ((ordinary, False), (ordinary, True), (study, True)):
                rgba = render(engine, source.astype(np.float32)/255, recipe | dict(digital_scan=digital))
                versions.append(np.rint(rgba[..., :3]/257).astype(np.uint8))
            for i, img in enumerate(versions):
                x = (width-img.shape[1])//2 + 12 + i*(width+12)
                sheet.paste(Image.fromarray(img), (x, y))
            y += source.shape[0] + 12
        sheet.save(folder / f'kodak_portra_400-{ev}.png')


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, help='directory containing the original library and resources/')
    parser.add_argument('--proofs', type=Path, help='new local directory; requires Pillow and scikit-image')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        root, base = Path(tmp), None
        if args.baseline:
            path = args.baseline.resolve()
            base = stack.enter_context(public_pair(path / LIB, path / 'resources', root / 'baseline'))
        ordinary = stack.enter_context(public_pair(ENGINE / 'build' / LIB, ENGINE / 'resources', root / 'regular'))
        study = stack.enter_context(public_pair(STUDY / LIB, STUDY / 'resources', root / 'study'))
        holdout(ordinary, study, base, negatives(root / 'regular'))
        untouched(ordinary, study, base)
        paper_independence(study)
        colour_ramps(study)
        scan_contract(study)
        check_pairing()
        if args.proofs:
            proofs(ordinary, study, args.proofs)
        print('Virtual-negative study PASS' + (' including separate baseline' if base else ''))


if __name__ == '__main__':
    run()
