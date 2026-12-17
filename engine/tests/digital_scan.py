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
    print('Digital scan PASS')


if __name__ == '__main__':
    run()
