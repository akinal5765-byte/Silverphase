"""Basic Tone: neutral linear ramp, colour ratios, branches and cache invalidation."""
import numpy as np
from digital_scan import Engine, settings

ev = np.arange(-7, 4.1, .125, dtype=np.float32)
row = .184 * np.exp2(ev)
chart = np.broadcast_to(row[None, :, None], (64, len(row), 3)).copy()
chart[32:] *= np.array([1.2, .9, .7], dtype=np.float32)
base = settings | dict(film_colour_active=False, output_cctf_encoding=False,
                       extended_dynamic_range=False)
edits = dict(basic_exposure_ev=-.25, basic_contrast=12, basic_highlights=-55,
             basic_shadows=37, basic_whites=-20, basic_blacks=-14)


def run():
    with Engine() as engine:
        def render(options):
            with engine.open(chart, base | options) as s:
                return s.render('full')[0].copy()[..., :3].astype(float)
        clean = render({})
        assert np.array_equal(clean, render(dict.fromkeys(edits, 0)))
        assert abs(clean[0, 56, 0] / 65535 - .184) < .001
        a = render(dict(basic_exposure_ev=1))
        assert np.max(abs(a[0, :61] - 2 * clean[0, :61])) <= 2
        for key, val in edits.items():
            if key == 'basic_exposure_ev':
                continue
            a = render({key: 75})
            assert np.max(abs(a - clean)) > 100, key
            assert np.array_equal(a[0,56], clean[0,56]), key
            if key in ('basic_whites', 'basic_highlights'):
                assert np.array_equal(a[0,:56], clean[0,:56])
            if key in ('basic_shadows', 'basic_blacks'):
                assert np.array_equal(a[0,56:], clean[0,56:])
            if key == 'basic_whites':
                assert np.array_equal(a[0,60], clean[0,60])
            if key == 'basic_blacks':
                assert np.array_equal(a[0,48], clean[0,48])
            b = render({key: -75})
            assert np.min(np.diff(a[0,:,0])) >= 0
            assert np.min(np.diff(b[0,:,0])) >= 0
            # Check both directions at a representative stop in each zone.
            sample = {'basic_contrast': 64, 'basic_highlights': 64, 'basic_shadows': 40,
                      'basic_whites': 74, 'basic_blacks': 16}[key]
            assert b[0,sample,0] < clean[0,sample,0] < a[0,sample,0], key
        for sign in (-100,100):
            extreme = render(dict(basic_highlights=sign, basic_shadows=-sign, basic_contrast=sign,
                                  basic_whites=-sign, basic_blacks=sign))
            assert np.min(np.diff(extreme[0,:,0])) >= 0
        toned = render(edits)
        assert np.max(abs(toned[40,:62,0]*.75 - toned[40,:62,1])) < 2
        assert np.array_equal(toned, render(edits | dict(striped=True)))
        with engine.open(chart, base | edits) as session:
            for tier in ('live', 'preview', 'full'):
                rgba, _ = session.render(tier)
                assert np.array_equal(rgba[..., :3], toned), tier
            session.set_params(dict.fromkeys(edits, 0))
            assert np.array_equal(session.render('full')[0][..., :3], clean)
        for digital in (False, True):
            recipe = dict(film_colour_active=True, digital_scan=digital)
            full = render(recipe | edits)
            assert not np.array_equal(full, render(recipe))
            mid = render(recipe | edits | dict(film_strength=50))
            assert np.max(abs(mid - (full + toned)/2)) <= 2
            with engine.open(chart, base | recipe) as s:
                s.render('full')
                s.set_params(edits)
                result, report = s.render('full')
                assert not report.negative_was_cached
                assert np.array_equal(result[...,:3], full)
    print('Basic Tone PASS')


if __name__ == '__main__':
    run()
