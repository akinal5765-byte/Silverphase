"""Evaluate held-out, independently developed linear ProPhoto RAW buffers on actual Metal.

See RAW-HOLDOUT.md for decoding, licenses, fixture IDs and interpretation.
No photograph, rendering, or derivative is written by this harness.
"""
import argparse, os, hashlib, json, platform, itertools, tempfile
from pathlib import Path
from contextlib import ExitStack
import numpy as np
from check_metal import APP, SPEC, snapshot
from controls import SRGB_ROMM
from virtual_scan import ENGINE, STUDY, LIB, STOCKS, public_pair, oklab, Y
# Input-only, normalized (x0, y0, x1, y1). No skin detector or calibration claim.
INITIAL_ROIS = {'a0002': {'skin_cheek_left': (0.301, 0.287, 0.36, 0.326), 'skin_cheek_right': (0.503, 0.282, 0.556, 0.32)},
        'a0388': {'skin_face_left': (0.344, 0.463, 0.37, 0.534), 'skin_face_right': (0.606, 0.519, 0.626, 0.583), 'blue_window': (0.8, 0.07, 0.85, 0.45)},
        'a0462': {'skin_face_center': (0.434, 0.341, 0.461, 0.385), 'skin_arm_left': (0.2, 0.51, 0.247, 0.58)},
        'a0541': {'skin_male_cheek': (0.35, 0.244, 0.38, 0.294), 'skin_female_cheek': (0.76, 0.274, 0.791, 0.33), 'candle_cluster': (0.067, 0.59, 0.55, 0.99)},
        'a0549': {'sign': (0.328, 0.022, 0.418, 0.446), 'cool_sky': (0.67, 0.1, 0.94, 0.43)},
        'a0582': {'skin_forehead': (0.553, 0.167, 0.652, 0.229), 'skin_cheek': (0.67, 0.297, 0.733, 0.361), 'shirt': (0.7, 0.62, 0.9, 0.86), 'bright_window_core': (0.06, 0.045, 0.17, 0.147)},
        'a0673': {'skin_left_cheek': (0.478, 0.587, 0.491, 0.61), 'skin_right_cheek': (0.52, 0.58, 0.537, 0.606), 'red_wall': (0.31, 0.19, 0.44, 0.57), 'neutral_white_digit': (0.216, 0.345, 0.257, 0.36)}}
INITIAL_HASHES = {'a0002': 'c35b85c7ec7acede39e51cd72a349740a04d37d9f7a244e2f27b2ac6bc15b15c',
        'a0388': '3d3b328f3e91ff2e105b3465170d1c01ba4a993efee9500a91bc3d22172d899d',
        'a0462': 'd9aa52df4e748521f415b2adaa101ca8664049310f4786da8cb7ce57c1fb4430',
        'a0541': '577bf7df6de0ba4a97572fef91602581637abae1680f54bdd7e12596e0221526',
        'a0549': '079240830cef5c12ad462d63b54f61b140039b58add7491c367a3c37a86aea2b',
        'a0582': '6e1d33b096c7094ca8707fb2a0ffebdc45be57e35d69acfdce92325f5b9c91bb',
        'a0673': '7f1d72d203f4d15a961ece659176aeda38fdc8e7f2a3f02589fe3d676b47bfa8'}
INDEPENDENT_ROIS = {'a0015': {'skin_cheek': [0.455, 0.347, 0.5, 0.374],
           'skin_shoulder': [0.7, 0.344, 0.76, 0.387],
           'sky': [0.05, 0.035, 0.23, 0.089]},
 'a0192': {'practical_wicks': [0.312, 0.251, 0.587, 0.753]},
 'a0239': {'skin_baby': [0.686, 0.64, 0.734, 0.671],
           'skin_father': [0.298, 0.304, 0.341, 0.335],
           'warm_drink': [0.217, 0.658, 0.303, 0.701]},
 'a0281': {'street_practicals': [0.26, 0.04, 0.7, 0.51], 'street_side_control': [0.03, 0.6, 0.19, 0.72]},
 'a0285': {'skin_left': [0.163, 0.296, 0.206, 0.328],
           'skin_right': [0.705, 0.389, 0.745, 0.417],
           'warm_light': [0.598, 0.015, 0.699, 0.077]},
 'a0323': {'bright_window': [0.705, 0.36, 0.784, 0.493], 'skin_cheek': [0.477, 0.514, 0.507, 0.551]}}
INDEPENDENT_HASHES = {'a0015': '03c2c648acdd29750965661ebdeefafc6e9be4c804b823b0f6f41335b1c44db5',
 'a0192': '121a57643fa569f7ebd154b2646d90c123819e298c31f75fb5488e3995069905',
 'a0239': '1e313f6238ca33ff937436a4bdbe3ff314b040874f2d3b60ea21ab473b93e2f5',
 'a0281': '42ad1168b9e101e79ba30cf35fabe6ace82dc90f2584316c14d1626b249d56a5',
 'a0285': 'b8e16c5372b64f770ca6fbbe55607e16017a1c83acdab4bb8756e561b5d96fea',
 'a0323': '31625ccc3484f94bc42fe2835c782e161b109867bb4a3e01267fdd1675a49589'}
E = (0.0, -1.35, 1.45)

def fp(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

def rect(a, r):
    (h, w) = a.shape[:2]
    (x0, y0, x1, y1) = r
    return a[round(h * y0):round(h * y1), round(w * x0):round(w * x1)]

def angle(a):
    return np.degrees(np.arctan2(a[..., 2], a[..., 1]))

def adist(a, b):
    return np.abs((a - b + 180) % 360 - 180)

def unit(v):
    return np.sqrt(np.square(v).sum(axis=-1))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--inputs', type=Path, required=True, help='original FiveK DNG directory')
    parser.add_argument('--decoded', type=Path, required=True, help='float32 .rgb plus .txt decode metadata')
    parser.add_argument('--tables', type=Path, required=True, help='the five pre-existing checked .warm tables')
    parser.add_argument('--output', type=Path, required=True, help='new empty results directory')
    parser.add_argument('--cohort', choices=('initial', 'independent'), default='initial')
    parser.add_argument('--weak-channel-floor', action='store_true', help='separate research-only Metal target')
    args = parser.parse_args()
    rois, hashes = ((INITIAL_ROIS, INITIAL_HASHES) if args.cohort == 'initial'
                    else (INDEPENDENT_ROIS, INDEPENDENT_HASHES))
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    tables = args.tables.resolve()
    os.environ[SPEC] = str(tables)
    if any((not (tables / (stock + '.warm')).is_file() for stock in STOCKS)):
        raise ValueError('Missing a checked stock table')
    repo = ENGINE.parent
    failed = []
    active = False
    variants = ENGINE / 'build' / ('virtual-warm-floor-test' if args.weak_channel_floor else 'virtual-warm-highlight-test')
    with ExitStack() as st:
        root = Path(st.enter_context(tempfile.TemporaryDirectory(prefix='sp112-raw-kernels-')))
        base = st.enter_context(public_pair(STUDY / LIB, STUDY / 'resources', root / 'before'))
        new = st.enter_context(public_pair(variants / LIB, variants / 'resources', root / 'after'))
        print('devices', base.capabilities(), new.capabilities(), flush=True)
        assert APP['auto_exposure'] is False and (not APP['input_cctf_decoding'])
        assert list(sorted((p.stem.split('-')[0] for p in args.decoded.glob('*.rgb')))) == sorted(rois)
        manifest = {'cohort': args.cohort, 'weak_channel_floor': args.weak_channel_floor, 'recipe': APP, 'stocks': STOCKS, 'ev': E, 'device': base.capabilities(), 'os': platform.platform(), 'tables': {f.name: fp(f) for f in sorted(tables.glob('*.warm'))}, 'kernels': {str(p.relative_to(repo)): fp(p) for p in [STUDY / LIB, STUDY / 'resources/spektrafilm.metallib', variants / LIB, variants / 'resources/spektrafilm.metallib']}, 'rois': rois}
        (out / 'manifest.json').write_text(json.dumps(manifest, indent=2))
        for path in sorted(args.decoded.glob('*.rgb')):
            name = path.stem.split('-')[0]
            f = out / f'{name}.json'
            raw_hash = fp(args.inputs / (path.stem + '.dng'))
            if raw_hash != hashes[name]:
                raise ValueError('Unexpected original ' + path.stem)
            s = path.with_suffix('.txt').read_text().split()
            (w, h) = map(int, s[:2])
            src = np.fromfile(path, np.float32).reshape(h, w, 3)
            assert np.isfinite(src).all() and np.percentile(src, 99) > 0.005
            if w <= 0 or h <= 0:
                raise ValueError('Bad frame geometry')
            srgb = src @ SRGB_ROMM.T
            floor = (srgb @ Y > 0.04) & (unit(oklab(srgb)[..., 1:]) > 0.028)
            meta = {'id': name, 'raw_sha256': raw_hash, 'linear_sha256': fp(path), 'width': w, 'height': h, 'decode': s[2:], 'region_results': [], 'stocks': [], 'hue_drift': [], 'retention': [], 'floor_n': int(floor.sum())}
            anchors = {}
            for ev in E:
                rgb = np.ascontiguousarray(src * np.float32(2 ** ev))
                c_before = []
                c_after = []
                for stock in STOCKS:
                    opts = APP | dict(film_stock=stock)
                    a = snapshot(base, rgb, opts)
                    b = snapshot(new, rgb, opts)
                    v = os.environ.pop(SPEC)
                    try:
                        off = snapshot(new, rgb, opts)
                    finally:
                        os.environ[SPEC] = v
                    assert np.array_equal(a, off) and a.shape == b.shape and np.isfinite(b).all(), (name, stock, ev)
                    (la, lb) = (oklab(a), oklab(b))
                    d = unit(lb - la)
                    mov = np.amax(np.abs(b - a), axis=2) > 2.01 / 65535
                    meta['stocks'].append(dict(stock=stock, ev=ev, off_exact=True, changed_frac=float(mov.mean()), max_Ok=float(d.max()), p99_Ok=float(np.percentile(d, 99)), max_dY=float(np.abs((b - a) @ Y).max())))
                    for (kind, r) in rois[name].items():
                        (sa, sb) = (rect(la, r), rect(lb, r))
                        dis = unit(sa - sb)
                        meta['region_results'].append(dict(region=kind, stock=stock, ev=ev, n=int(dis.size), mean_Ok=float(dis.mean()), max_Ok=float(dis.max()), changed_frac=float(rect(mov, r).mean())))
                        if ev == 0.0:
                            anchors[stock, kind] = (sa.copy(), sb.copy())
                        else:
                            (aa, bb) = anchors[stock, kind]
                            stable = (unit(sa[..., 1:]) > 0.025) & (unit(aa[..., 1:]) > 0.025) & (aa[..., 0] > 0.12) & (sa[..., 0] > 0.12)
                            if stable.sum() >= 12:
                                x = adist(angle(sa), angle(aa))[stable]
                                y = adist(angle(sb), angle(bb))[stable]
                                df = y - x
                                meta['hue_drift'].append(dict(region=kind, stock=stock, ev=ev, n=len(x), mean108=float(x.mean()), mean112=float(y.mean()), change=float(df.mean()), med_change=float(np.median(df))))
                    c_before.append(la[floor, 1:])
                    c_after.append(lb[floor, 1:])
                for (i, j) in itertools.combinations(range(len(STOCKS)), 2):
                    o = unit(c_before[i] - c_before[j]).mean()
                    n = unit(c_after[i] - c_after[j]).mean()
                    meta['retention'].append(dict(ev=ev, stocks=[STOCKS[i], STOCKS[j]], s108=float(o), s112=float(n), ratio=float(n / o)))
            active |= any((row['changed_frac'] > 0 for row in meta['stocks']))
            failed.extend((dict(id=name, **q) for q in meta['retention'] if q['ratio'] < 0.95))
            f.write_text(json.dumps(meta, indent=2))
            print(name, '15 pairs + 15 disabled/verifiable', 'lowest stock retention', min((v['ratio'] for v in meta['retention'])), flush=True)
    if not active:
        raise RuntimeError('Candidate never activated; not a valid comparison.')
    (out / 'separation_failures.json').write_text(json.dumps(failed, indent=2))
    if failed:
        raise SystemExit(f'{len(failed)} stock comparisons below 95%; see separation_failures.json')
if __name__ == '__main__':
    main()
