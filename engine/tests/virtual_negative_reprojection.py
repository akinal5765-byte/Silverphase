"""Audit the virtual negative with the actual native film kernels.

This does not scan/interpret a physical negative, nor change any app output.
The optional readout experiment is a bounded *diagnostic*, before the
display look. It is not a replacement for the stock's tone scale.
"""
import argparse
import ctypes as ct
from dataclasses import dataclass
import itertools
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from virtual_scan import ENGINE, SPECIAL, STOCKS, Y, negatives, oklab

PROBE = ENGINE / "build/virtual-negative-probe"
D0 = .184
DSTEP = .025                        # log2 channel EV for central differences
MAX_STEP = 1.4                     # EV-vector trust radius per iteration
DAMPING = .0015                    # density per EV, purely numerical
FIT_TOL = .0005                    # L2 three-layer residual, density
AGREEMENT = .05                    # L2 RGB EV, across independently seeded fits
TRESPASS = .05                    # L2 EV, response to the explicit +/- .001 D stress
DENSITY_STRESS = .001              # audit stress, not measured scanner/noise variance
GAIN_FLOOR = .00015                # reject numerical ties in density reprojection
MIN_SLOPE = .035                   # density / EV, conservative chosen probe rule
MAX_CONDITION = 12
CORRECTION = .18                   # max L2 change in centred log2 chroma, EV
PROFILES = (*STOCKS, *sorted(SPECIAL), "ilford_hp5_plus_400")

# Linear matrices and D65 -> D50 Bradford from CSS Color 4's reference code
# (https://www.w3.org/TR/css-color-4/#color-conversion-code). ProPhoto is
# deliberately not filled by just tagging the same RGB triple P3/ProPhoto.
XYZ_SRGB = np.array([[.4123907992659593, .3575843393838780, .1804807884018343],
                    [.2126390058715103, .7151686787677559, .0721923153607337],
                    [.0193308187155918, .1191947797946260, .9505321522496607]])
XYZ_P3 = np.array([[.4865709486482162, .2656676931690930, .1982172852343625],
                  [.2289745640697488, .6917385218365064, .0792869140937450],
                  [0., .0451133818589026, 1.0439443689009760]])
D50_D65 = np.array([[1.0479297925449969, .0229468706016097, -.0501922662892052],
                   [.0296278087700560, .9904344267538799, -.0170737990634188],
                   [-.0092430406462045, .0150551914902982, .7518742814281371]])
ROMM_XYZ = np.array([[1.3457868816471583, -.2555720873797946, -.0511018649755453],
                   [-.5446307051249019, 1.5082477428451468, .0205274474364214],
                   [0., 0., 1.2119675456389454]])
ROMM_SRGB = ROMM_XYZ @ D50_D65 @ XYZ_SRGB
ROMM_P3 = ROMM_XYZ @ D50_D65 @ XYZ_P3
SRGB_ROMM = np.linalg.inv(ROMM_SRGB)


class PlaneProbe:
    """The C++ test driver returns the float32 CMY and #108's pre-shoulder RGB."""

    def __init__(self, resources, stock, space):
        self.lib = ct.CDLL(str(PROBE / "libvirtual_negative_probe.dylib"))
        self.lib.vn_probe_error.restype = ct.c_char_p
        self.lib.vn_probe_open.argtypes = [ct.c_char_p] * 3
        self.lib.vn_probe_open.restype = ct.c_void_p
        self.lib.vn_probe_close.argtypes = [ct.c_void_p]
        self.lib.vn_probe_close.restype = None
        rgbf = np.ctypeslib.ndpointer(np.float32, flags="C_CONTIGUOUS")
        self.lib.vn_probe_plane.argtypes = [ct.c_void_p, rgbf, ct.c_uint32, rgbf, ct.c_bool]
        self.lib.vn_probe_plane.restype = ct.c_bool
        self.handle = self.lib.vn_probe_open(str(resources).encode(), stock.encode(), space.encode())
        if not self.handle:
            raise RuntimeError(self.lib.vn_probe_error().decode())

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.lib.vn_probe_close(self.handle)

    def plane(self, data, readout=False):
        flat = np.ascontiguousarray(data.reshape(-1, 3), dtype=np.float32)
        result = np.empty_like(flat)
        for start in range(0, flat.shape[0], 8192):
            block = flat[start:start+8192]
            dest = result[start:start+len(block)]
            if not self.lib.vn_probe_plane(self.handle, block, len(block), dest, readout):
                raise RuntimeError(self.lib.vn_probe_error().decode())
        return result.reshape(data.shape).astype(np.float64)

    def develop(self, q):
        return self.plane(D0 * np.exp2(q))


def norm(a):
    return np.linalg.norm(a, axis=-1)


def chroma_ev(rgb):
    u = np.log2(np.maximum(rgb, 1e-12))
    return u-u.mean(axis=-1, keepdims=True)


def sigmoid(x, a, b):
    t = np.clip((x-a)/(b-a), 0, 1)
    return t*t*(3-2*t)


def jacobian(probe, q):
    delta = DSTEP * np.eye(3)[:, None, :]
    d = probe.develop(np.concatenate((q[None]+delta, q[None]-delta), axis=0))
    return ((d[:3]-d[3:])/(2*DSTEP)).transpose(1, 2, 0)


def fit(probe, q, target, cycles):
    """Box-bounded, damped least squares with short trial steps and stable tails."""
    q = np.clip(q, -15, 13)
    d = probe.develop(q)
    for _ in range(cycles):
        u, s, vh = np.linalg.svd(jacobian(probe, q), full_matrices=False)
        v = np.einsum("nki,ni->nk", u.transpose(0, 2, 1), target-d)
        dq = np.einsum("nki,ni->nk", vh.transpose(0, 2, 1), v * s/(s*s + DAMPING**2))
        dq *= np.minimum(1., MAX_STEP/np.maximum(norm(dq), 1e-12))[:, None]
        tries = np.clip(q[None] + np.array([0., 1., .5, .25])[:, None, None]*dq[None], -15, 13)
        dens = probe.develop(tries)
        choice = norm(dens-target[None]).argmin(axis=0)
        cols = np.arange(len(q))
        q, d = tries[choice, cols], dens[choice, cols]
    return q, norm(d-target)


@dataclass
class Recovery:
    q: np.ndarray
    residual: np.ndarray
    smin: np.ndarray
    condition: np.ndarray
    second_distance: np.ndarray
    fit_count: np.ndarray

    @property
    def reliable(self):
        return ((self.residual <= FIT_TOL) & (self.smin >= MIN_SLOPE)
                & (self.condition <= MAX_CONDITION) & (self.fit_count >= 2)
                & (self.second_distance <= AGREEMENT))


def recover(probe, target, readout):
    # Initialize from density only: the stock's grey ladder and the current
    # reader's colour estimate. Never start from a held-out input or label.
    grey = np.arange(-12., 11.1, .2)
    densities = probe.develop(np.repeat(grey[:, None], 3, axis=1))
    means = densities.mean(axis=-1)
    monotone = np.r_[True, means[1:] > np.maximum.accumulate(means[:-1])+1e-7]
    e = np.interp(target.mean(axis=-1), means[monotone], grey[monotone])
    z = chroma_ev(readout)
    starts = np.stack((e[:, None]+z, np.repeat(e[:, None], 3, axis=1),
                       (e+.65)[:, None]+.55*z+np.array([-.7, .12, .55]),
                       (e-.65)[:, None]+.8*z+np.array([.6, -.25, -.54])))
    q, error = fit(probe, starts.reshape(-1, 3), np.tile(target, (len(starts), 1)), 17)
    q, error = q.reshape(starts.shape), error.reshape(starts.shape[:-1])
    cols = np.arange(len(target))
    best = error.argmin(axis=0)
    best_q = q[best, cols]
    good = error <= FIT_TOL
    distance = np.where(good, norm(q-best_q[None]), 0).max(axis=0)
    s = np.linalg.svd(jacobian(probe, best_q), compute_uv=False)
    return Recovery(best_q, error[best, cols], s[:, -1],
                    s[:, 0]/np.maximum(s[:, -1], 1e-12), distance, good.sum(axis=0))


def project_chroma(probe, rgb, target, radius):
    """Allow each reconstruction one common exposure. Compare dye-layer fit."""
    h = chroma_ev(rgb)
    ev = np.linspace(-12., 12., 49)
    d = norm(probe.develop(h[None]+ev[:, None, None])-target[None])
    centre = ev[d.argmin(axis=0)]
    for i in range(12):
        options = centre[None]+(radius * (2.**-i))*np.arange(-2, 3)[:, None]
        distances = norm(probe.develop(h[None]+options[..., None])-target[None])
        ix = distances.argmin(axis=0)
        centre = options[ix, np.arange(len(centre))]
    return norm(probe.develop(h+centre[:, None])-target)


def candidate(before, recovered, trusted, matrix, preserve):
    # Offline hypothesis: move only a little in chromaticity, under supported
    # normal development. Keep #108's luminance and the majority of its colour
    # departure. Never produce an unrepresentable sRGB positive; the wider
    # held-out input still checks the inverse, not a new delivery gamut.
    target = np.exp2(recovered.q) @ matrix.T
    gamut = target.min(axis=-1)/np.maximum(target.max(axis=-1), 1e-12)
    strength = (.16 * sigmoid(recovered.smin, MIN_SLOPE, .11)
                * sigmoid(gamut, .003, .04)
                * sigmoid(norm(chroma_ev(before)), .008, .075) * trusted)
    if preserve:
        strength[:] = 0
    change = (chroma_ev(target)-chroma_ev(before))*strength[:, None]
    change /= np.sqrt(1+(norm(change)/CORRECTION)**2)[:, None]
    changed = before*np.exp2(change)
    changed *= ((before @ Y)/np.maximum(changed @ Y, 1e-12))[:, None]
    return np.where((strength > 0)[:, None], changed, before)


def chart(space, confirmation):
    # Log-hue rays and radii intentionally do not overlap #108's training set.
    # The skin and light colours are proxies, not skin or lamp spectra.
    # The confirmation rays and stops are new even relative to the first
    # diagnostic grid used to choose a conservative correction strength.
    stops = np.array([-7.35, -4.9, -2.4, -1.45, -.6, .25, 1.35, 1.85, 2.85, 3.65, 4.2, 6.8, 9.1]
                     if confirmation else
                     [-7., -4.5, -2.75, -1.3, -.35, .4, 1.15, 1.7, 2.3, 3.4, 4.3, 6.5, 8.6])
    skin = np.array([[1., .69, .57], [1.12, .59, .47], [1.20, .49, .37]])
    cool = np.array([.83, 1.04, 1.18])
    warm = np.array([1.25, 1., .77])
    rays = np.vstack(([1., 1., 1.], cool, warm, skin, skin*cool, skin*warm,
                      [1., .255, .049], [1., .72, .084], [.032, .2, 1.0]))
    n, phase = (31, .0397) if confirmation else (29, .1123)
    r = [.13, .37, .68, 1.17, 1.60] if confirmation else [.17, .31, .63, 1.1, 1.45]
    a = 2*np.pi*(np.arange(n)[:, None]/n + phase + np.arange(3)/3)
    grid = (10 ** (.58*np.array(r)[:, None, None]*np.cos(a))).reshape(-1, 3)
    rays = np.concatenate((rays, grid))
    rays /= (rays @ Y)[:, None]
    if space == "ProPhoto RGB":
        rays = rays @ ROMM_SRGB.T
        rays[0] = 1.
        p3 = np.array([[1., .11, .075], [.037, 1., .04], [.12, .31, 1.], [1., .69, .045]])
        p3 /= (p3 @ XYZ_P3[1])[:, None]
        assert np.any((p3 @ ROMM_P3.T @ SRGB_ROMM.T) < 0)
        rays = np.concatenate((rays, p3 @ ROMM_P3.T))
    q = np.log2(rays)[:, None]+stops[None, :, None]
    return q.reshape(-1,3), np.tile(stops, len(rays)), np.repeat(np.arange(len(rays)), len(stops))


def run_stock(resources, stock, space, confirmation):
    info = json.loads((resources / "profiles" / (stock+".json")).read_text())["info"]
    mono = info.get("channel_model") in {"bw", "monochrome", "chromogenic_monochrome"}
    to_srgb = SRGB_ROMM if space == "ProPhoto RGB" else np.eye(3)
    from_srgb = ROMM_SRGB if space == "ProPhoto RGB" else np.eye(3)
    q, stop, location = chart(space, confirmation)
    with PlaneProbe(resources, stock, space) as p:
        d = p.develop(q)
        before = p.plane(d, readout=True)
        readout = before @ from_srgb.T
        answer = recover(p, d, readout)

        # Positive controls. Inputs already clipped upstream cannot be
        # recovered by any inversion. Two very different exposures are known
        # to be the same input *after* clipping, and must read identically.
        clipped = np.minimum([[1.4, 2.8, .29], [4.5, 18., .29]], 1.)
        density = p.plane(clipped)
        np.testing.assert_array_equal(density[0], density[1])
        np.testing.assert_array_equal(p.plane(density, True)[0], p.plane(density, True)[1])

        safe = answer.reliable
        raw_error = norm(answer.q-q)
        # Estimate a conservative worst local direction: perturb the observed
        # CMY along the least-sensitive response and solve again from that
        # solution. This cannot use the known input as a prior.
        drift = np.zeros(len(q))
        if safe.any():
            u, _, _ = np.linalg.svd(jacobian(p,answer.q[safe]), full_matrices=False)
            start = np.tile(answer.q[safe], (2, 1))
            shift = DENSITY_STRESS*u[:, :, -1]
            targets = np.concatenate((d[safe]+shift, d[safe]-shift))
            noisy, _ = fit(p,start,targets,8)
            drift[safe] = np.maximum(*norm(noisy-start).reshape(2,-1))
        robust = safe & (drift <= TRESPASS)
        revised = candidate(before, answer, robust, to_srgb, mono or stock in SPECIAL)
        np.testing.assert_array_equal(revised[~robust], before[~robust])
        if mono:
            np.testing.assert_array_equal(revised,before)
            assert not robust.any(), (stock,"rank-one film falsely claims colour recovery")
        np.testing.assert_allclose(revised @ Y, before @ Y, rtol=3e-14, atol=1e-12)
        assert norm(chroma_ev(revised)-chroma_ev(before)).max() < CORRECTION+1e-9

        mask = robust & (stop >= -2.75) & (stop <= 4.3) & (location > 0)
        proposed = np.any(revised != before, axis=-1)
        measure = mask | proposed
        lo = project_chroma(p, readout[measure], d[measure], .25) if measure.any() else np.empty(0)
        hi = project_chroma(p, revised[measure] @ from_srgb.T, d[measure], .25) if measure.any() else np.empty(0)
        # The candidate must earn its change using the known *density*, not
        # the held-out scene RGB. A 1D projection can be approximate: require
        # a finite margin rather than considering a tie evidence.
        a = np.flatnonzero(measure)
        weight = sigmoid(lo-hi, GAIN_FLOOR, .002)
        active = (weight > 0) & proposed[measure]
        partial = before[a].copy()
        if active.any():
            old = before[a[active]]
            correction = (chroma_ev(revised[a[active]])-chroma_ev(old))*weight[active,None]
            col = old*np.exp2(correction)
            partial[active] = col*((old@Y)/(col@Y))[:, None]
            # The transition itself must improve reprojection, not just
            # its far endpoint. In ambiguous cases select the baseline.
            hi[active] = project_chroma(p,partial[active] @ from_srgb.T,d[a[active]],.25)
        accept = active & (hi <= lo)
        revised[measure] = np.where(accept[:,None], partial, before[a])
        hi = np.where(accept,hi,lo)
        np.testing.assert_array_equal(revised[location==0],before[location==0])
        np.testing.assert_allclose(revised @ Y, before @ Y, rtol=3e-14, atol=1e-12)
        # Ground truth labels define only the documented report slices;
        # neither run-time proposal nor selection uses these labels.
        target = (D0*np.exp2(q[mask])) @ to_srgb.T
        real = np.all(target > 0., axis=-1)
        hue0 = oklab(before[mask][real])
        hue1 = oklab(revised[mask][real])
        hues = oklab(target[real])
        def hue_offset(x):
            angle = np.arctan2(x[:,2],x[:,1])-np.arctan2(hues[:,2],hues[:,1])
            return np.abs((np.rad2deg(angle)+180.)%360.-180.)

        in_normal = (stop >= -2.75) & (stop <= 4.3)
        normal_error = raw_error[safe & in_normal]
        stress = (stop >= 6.5) | (stop <= -4.5)
        risk = bool(np.any(raw_error[safe & in_normal] > .09))
        def recovered(a):
            return [float(np.mean(a)), float(np.percentile(a, 95))] if a.size else None

        out_of_gamut = np.any((np.exp2(q) @ to_srgb.T) < -.00001, axis=-1)
        table = dict(stock=stock, space=space, total=len(q), reliable=int(safe.sum()),
                     rejected_extreme=int((stress & ~robust).sum()), robust=int(robust.sum()),
                     density_stress_max_drift_ev=float(drift[safe].max()) if safe.any() else None,
                     stress_failures=int((safe & ~robust).sum()),
                     reliable_normal_error_ev=recovered(normal_error),
                     unsafe_consensus=risk, inverse_dye_error=recovered(answer.residual[safe]),
                     normal_reprojected=int(mask.sum()), tried=int(proposed.sum()), accepted=int(accept.sum()),
                     out_of_srgb=int(out_of_gamut.sum()), out_of_srgb_accepted=int((accept & out_of_gamut[measure]).sum()),
                     base_reproject=recovered(lo[mask[measure]]), trial_reproject=recovered(hi[mask[measure]]),
                     base_hue_deg=recovered(hue_offset(hue0)), trial_hue_deg=recovered(hue_offset(hue1)),
                     maximum_safe_normal_error=float(normal_error.max()) if normal_error.size else None)
        if space == "sRGB" and stock in {"kodak_portra_400", "lomography_lomochrome_metropolis_fotufilm"}:
            orange = np.array([[1., .255, .049]])
            orange /= (orange @ Y)[:, None]
            q0 = np.log2(orange) + (1.7 if stock == "kodak_portra_400" else 9.1)
            _, _, axes = np.linalg.svd(jacobian(p, q0))
            pair = np.concatenate((q0-.4*axes[:, -1], q0+.4*axes[:, -1]))
            d_pair = p.develop(pair)
            separation = float(norm(d_pair[1]-d_pair[0]))
            if stock == "kodak_portra_400":
                assert separation > .02, "Ordinary orange probe unexpectedly lost density information"
            else:
                assert separation < .001, "Plateau fixture no longer has an ambiguous inverse"
            table["orange_0p8ev_density_separation"] = separation
        print(json.dumps(table, ensure_ascii=False), flush=True)
        # Use the same recovered and rejected samples to compare the overall
        # film signature, not just the selected areas where the patch changes.
        return table, oklab(before), oklab(revised)


def main():
    a=argparse.ArgumentParser(description=__doc__)
    a.add_argument("--all-stocks", action="store_true", help="cover the full public catalogue")
    a.add_argument("--spaces", nargs="+", default=["sRGB", "ProPhoto RGB"], choices=["sRGB", "ProPhoto RGB"])
    a.add_argument("--stock", nargs="+", help="specific stock IDs for a focused repro")
    a.add_argument("--confirmation", action="store_true", help="a second set of unseen exposure/color rays")
    a.add_argument("--report", type=Path, help="new JSON file; never overwritten")
    args=a.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        resources=Path(tmp)/"resources"
        shutil.copytree(PROBE/"resources", resources)
        shutil.copytree(ENGINE/"resources_product/profiles", resources/"profiles", dirs_exist_ok=True)
        report=[]
        for space in args.spaces:
            looks = {}
            for stock in args.stock or (list(negatives(resources)) if args.all_stocks else PROFILES):
                result, before, revised = run_stock(resources,stock,space,args.confirmation)
                report.append(result)
                if stock in STOCKS:
                    looks[stock]=(before,revised)
            for (j,a),(k,b) in itertools.combinations(looks.items(),2):
                # Geometric retention of differences, not a subjective rating.
                initial=norm(a[0][:,1:]-b[0][:,1:]).mean()
                retained=norm(a[1][:,1:]-b[1][:,1:]).mean()/initial
                print(f"{space} {j} / {k}: {retained:.3f} of #108 chroma distance", flush=True)
        if args.report:
            with args.report.open("x") as f:
                json.dump(report,f,indent=2)
                f.write("\n")
        if any(row["unsafe_consensus"] for row in report):
            raise RuntimeError("Multi-start gate accepted an incorrect normal-exposure inverse")
        if any(row["out_of_srgb_accepted"] for row in report):
            raise RuntimeError("A proposed change crossed the audit's sRGB support boundary")


if __name__=="__main__":
    main()
