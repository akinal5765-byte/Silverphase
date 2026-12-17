"""Check the floating positive branch, cached reprints and the film mix."""
import numpy as np
from product_blackwhite import COMMON, Engine

P = 48
row = np.repeat(.18 * np.exp2(np.arange(-3, 10, dtype=np.float32)), P)
image = np.broadcast_to(row[None, :, None], (96, len(row), 3)).copy()
settings = COMMON | dict(product_defaults=True, film_stock='kodak_portra_400',
                         print_stock='kodak_supra_endura', extended_dynamic_range=True)


def highlight_probe(engine):
    """Report highlight colour retention. The optical branch is a comparator, not a target."""
    patches = np.array([[1, 1, 1], [.95, 1, 1.05], [1, .62, .47], [1, .72, .09]], np.float32)
    exposures = .18 * np.exp2(np.arange(6, dtype=np.float32))
    chart = patches[:, None, :] * exposures[None, :, None]
    chart = chart.repeat(96, axis=0).repeat(96, axis=1)
    for digital in (True, False):
        options = settings | dict(digital_scan=digital, extended_dynamic_range=False)
        with engine.open(chart, options) as session:
            rgb = session.render('full')[0][48::96, 48::96, :3].astype(float) / 257
            print('Digital' if digital else 'Print', 'sRGB, 0 to +5 EV')
            for name, row in zip(('neutral', 'cool white', 'warm', 'yellow'), rgb):
                print(name, np.rint(row).astype(int).tolist())
            if digital:
                assert np.all(np.diff(rgb[0].mean(axis=1)) > 0)
                assert np.max(np.ptp(rgb[0], axis=1)) < 2


def paper_independence(engine):
    """Fresh sessions isolate paper selection from the cached reprint test."""
    patches = np.array([[1, 1, 1], [.95, 1, 1.05], [1, .62, .47], [1, .72, .09]], np.float32)
    exposures = .18 * np.exp2(np.arange(-3, 7, dtype=np.float32))
    chart = (patches[:, None, :] * exposures[None, :, None]).repeat(64, 0).repeat(64, 1)

    def render(stock, paper, digital):
        options = settings | dict(film_stock=stock, print_stock=paper, digital_scan=digital,
                                  extended_dynamic_range=False)
        with engine.open(chart, options) as session:
            return session.render('full')[0][:, :, :3].copy()

    for stock in ('kodak_portra_400', 'kodak_gold_200', 'fujifilm_pro_400h', 'kodak_ektar_100'):
        a, b = 'kodak_supra_endura', 'kodak_endura_premier'
        # The optical control must detect a change for this pair of papers.
        assert not np.array_equal(render(stock, a, False), render(stock, b, False)), stock
        scan = render(stock, a, True)
        np.testing.assert_array_equal(scan, render(stock, b, True), err_msg=stock)
        gray = scan[32, 32::64].astype(float) / 257
        assert np.all(np.diff(gray.mean(axis=1)) > 0), stock
        assert np.ptp(gray, axis=1).max() < 2, stock
        print(stock, 'paper-independent gray ramp (-3 to +6 EV)', np.rint(gray.mean(axis=1)).astype(int))


def colour_ramps(engine):
    """Synthetic linear reflectance ratios. These are regression probes, not measured skin."""
    patches = np.array([[1, 1, 1], [1, .62, .47], [1, .45, .31], [1, .76, .62],
                        [1, .32, .47], [.95, 1, 1.05], [1, .72, .09], [.1, .33, 1],
                        [.07, .88, .16], [1, .025, .015], [.9, .02, 1]], np.float32)
    stops = np.arange(-4, 6.1, .25, dtype=np.float32)
    chart = (.18 * patches[:, None, :] * np.exp2(stops[None, :, None])).repeat(40, 0).repeat(40, 1)
    stocks = ['kodak_portra_400', 'kodak_gold_200', 'fujifilm_pro_400h',
              'kodak_ektar_100', 'kodak_vision3_500t']
    looks = []
    for stock in stocks:
        recipe = settings | dict(film_stock=stock, digital_scan=True, output_cctf_encoding=False)
        with engine.open(chart, recipe) as session:
            rgb = session.render('full')[0][20::40, 20::40, :3].astype(float) / 65535
        y = rgb @ np.array([.2126, .7152, .0722])
        assert np.all(np.diff(y, axis=1) > 0), (stock, 'reversed tone', np.diff(y).min())
        assert np.all(np.diff(rgb[1:4, 12:25], axis=2) < 0), (stock, 'warm channel order')
        assert np.ptp(rgb[5, -1]) < np.ptp(rgb[5, 24]), (stock, 'near-white cast')
        assert rgb[6, 28, 0] - rgb[6, 28, 2] > .15, (stock, 'bleached yellow')
        looks.append(rgb[1:, 12:25])
        print(stock, '11 colour ramps, minimum luminance increment', round(np.diff(y).min(), 6))
    for i, look in enumerate(looks):
        for other in looks[:i]:
            assert np.max(np.abs(look - other)) > .005, stocks[i]


def scan_contract(engine):
    """Exercise the actual mobile/desktop working space and print-stage controls."""
    rng = np.random.default_rng(16)
    source = rng.uniform(.03, .76, (192, 256, 3)).astype(np.float32)
    recipe = settings | dict(digital_scan=True, input_color_space='ProPhoto RGB',
                             output_color_space='ProPhoto RGB', output_cctf_encoding=False)
    with engine.open(source, recipe) as session:
        scan = session.render('full')[0]
        for tier in ('live', 'preview'):
            np.testing.assert_array_equal(scan, session.render(tier)[0])
        session.set_params(dict(striped=True, strip_rows=48))
        np.testing.assert_array_equal(scan, session.render('full')[0])
        session.set_params(dict(digital_intermediate_blue_compensation=True))
        np.testing.assert_array_equal(scan, session.render('full', reprint=True)[0])
        session.set_params(dict(digital_intermediate=True))
        cineon = session.render('full', reprint=True)[0]
        assert not np.array_equal(scan, cineon)
        session.set_params(dict(digital_scan=False))
        np.testing.assert_array_equal(cineon, session.render('full', reprint=True)[0])
        for key, value in [('camera_filter', 'w25'), ('dir_couplers_amount', .3),
                           ('density_curve_gamma', 1.2)]:
            with engine.open(source, recipe | {key: value}) as changed:
                assert not np.array_equal(scan, changed.render('full')[0]), key
    # A non-zero match and real halation must not leak into the blend's clean side.
    with engine.open(source, recipe | dict(film_match_ev=1, camera_prep_exposure_ev=1,
                                          halation_active=True)) as session:
        full = session.render('full')[0].astype(float)
        session.set_params(dict(film_strength=0))
        clean = session.render('full', reprint=True)[0].astype(float)
        np.testing.assert_allclose(clean[..., :3] / 65535, source, rtol=0, atol=2e-4)
        session.set_params(dict(film_strength=50))
        half = session.render('full', reprint=True)[0]
        np.testing.assert_allclose(half, (full + clean) / 2, rtol=0, atol=2)
    print('ProPhoto tiers, strips, Cineon, filter, development and clean mix PASS')


def run():
    with Engine() as engine, engine.open(image, settings) as session:
        paper = session.render('full')[0].copy()

        def change(**values):
            session.set_params(values)
            pixels, report = session.render('full', reprint=True)
            assert report.negative_was_cached, values
            return pixels.copy()

        positive = change(digital_scan=True)
        samples = positive[48, P//2::P, :3].mean(axis=1)
        print('Portra 400 RGB mean, -3 to +9 EV:', np.round(samples / 257, 2))
        assert np.all(np.diff(samples) > 0)
        assert not np.array_equal(positive, paper)
        assert np.array_equal(positive, change(print_exposure=2, y_filter_shift=10, m_filter_shift=-5))
        assert np.array_equal(positive, change(print_exposure=1, y_filter_shift=0, m_filter_shift=0))
        for key in ('scan_exposure_ev', 'scan_softness', 'scan_contrast', 'scan_warmth', 'scan_tint'):
            assert not np.array_equal(positive, change(**{key: 1 if key == 'scan_exposure_ev' else 30}))
            assert np.array_equal(positive, change(**{key: 0}))
        half = change(film_strength=50).astype(float)
        neutral = change(film_strength=0).astype(float)
        assert np.max(np.abs(half - (positive + neutral) / 2)) <= 2
        assert np.array_equal(positive, change(film_strength=100))
        assert np.array_equal(paper, change(digital_scan=False))
        assert np.array_equal(positive, change(digital_scan=True, striped=True))
    with Engine() as engine:
        highlight_probe(engine)
        paper_independence(engine)
        colour_ramps(engine)
        scan_contract(engine)
    print('Digital scan PASS')


if __name__ == '__main__':
    run()
