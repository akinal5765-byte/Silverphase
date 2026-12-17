"""Pack the prototype's float32 payloads from the checked, local .npz fit."""
import argparse
from pathlib import Path

import numpy as np

from controls import Y
from virtual_scan import STOCKS


def export_tables(source, destination):
    destination.mkdir()
    for stock in STOCKS:
        file = source / f'{stock}-warm.npz'
        if not file.exists():
            continue
        with np.load(file, allow_pickle=False) as fitted:
            neutral = fitted['neutral']
            mean = neutral.mean(axis=-1)
            assert np.all(np.diff(mean) > 0)
            uniform = np.linspace(mean[0], mean[-1], 2048)
            wedge = np.stack([np.interp(uniform, mean, c)
                             for c in (*neutral.T, fitted['gray'])], axis=-1)
            ranges = fitted['ranges']
            axes = fitted['axes']
            lut = fitted['warm']
            assert lut.shape == (27, 21, 21, 2)
            assert np.all(ranges[:, 1] > ranges[:, 0])
            assert np.all(np.abs(lut) < .20)  # detect unit/layout mistakes
            data = np.r_[[mean[0], (len(uniform)-1)/(mean[-1]-mean[0])],
                         ranges[:, 0],
                         np.array([26, 20, 20])/(ranges[:, 1]-ranges[:, 0]),
                         axes.reshape(-1), [0, 0], wedge.reshape(-1), lut.reshape(-1)]
            assert data.size == 16+2048*4+27*21*21*2 and np.isfinite(data).all()
            out = destination / f'{stock}.warm'
            data.astype('<f4').tofile(out)
            print(f'{out.name}: {out.stat().st_size} bytes')


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='output directory of fit_tables.py')
    parser.add_argument('destination', type=Path, help='new directory for the shader test tables')
    arguments = parser.parse_args()
    export_tables(arguments.source, arguments.destination)


if __name__ == '__main__':
    run()
