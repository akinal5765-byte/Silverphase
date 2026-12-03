"""Offline transport-scratch proof, not a measured scanner or film-dye model.

References: Kodak, Handling of Processed Film; Trumpy and Gschwind, SMPTE
123(3), 2014; Xu et al., Restoring scratched cine-film via reducing light
scattering, Heritage Science, 2021. The characteristic lengthwise geometry,
separate base/emulsion responses and appearance under different lighting
inform this original approximation. No reference pixels are inputs.
"""
from dataclasses import dataclass
import numpy as np
from scipy.interpolate import PchipInterpolator
from film_dust_reference import FORMATS

@dataclass(frozen=True)
class Scratch:
    cross: float
    along: float
    length_mm: float
    sigma_mm: float
    tilt: float
    strength: float
    kind: str
    detail_seed: int

def tracks(seed, gate):
    """A sparse, seeded programme. Transport marks are all longitudinal."""
    rng=np.random.default_rng(np.random.SeedSequence([seed,FORMATS[gate][-1],0x5ca7c4]))
    count=int(rng.choice((0,1,2,3),p=(.17,.41,.33,.09)))
    result=[]
    for _ in range(count):
        result.append(Scratch(
            float(rng.uniform(.035,.965)),float(rng.uniform(.095,.905)),
            float(rng.uniform(.28,1.42) if gate in ('super8','16mm') else rng.uniform(.42,2.1)),
            float(rng.uniform(.00105,.0031)),float(rng.uniform(-.015,.015)),
            float(rng.uniform(.56,.94)),
            str(rng.choice(('base','deep','partial'),p=(.65,.26,.09))),
            int(rng.integers(0,2**32))))
    return result

def scratch_fields(seed, gate, size, crop=None, *, transport, marks=None):
    """Return three independent coverage fields for an upright pre-crop gate.

    Transport is the film advance axis in the gate, not the orientation of
    the phone or final canvas. Rotate/mirror the rendered gate with the photo.
    The optional marks argument is diagnostic only.
    """
    if transport not in ('vertical','horizontal'):
        raise ValueError("supply the film-advance axis in the gate")
    w,h=size
    x0,y0,x1,y1=crop if crop is not None else (0,0,w,h)
    if not (0 <= x0 < x1 <= w and 0 <= y0 < y1 <= h):
        raise ValueError("crop outside full gate")
    gw,gh=FORMATS[gate][:2]
    mm=min(gw/w,gh/h)
    ss=max(1,int(np.ceil(4800/max(w,h))))
    xt=(np.arange(x0*ss,x1*ss)+.5)/ss
    yt=(np.arange(y0*ss,y1*ss)+.5)/ss
    if transport=='vertical':
        caxis,laxis,cn,ln=xt,yt,w,h
    else:
        caxis,laxis,cn,ln=yt,xt,h,w
    result=np.zeros((3,y1-y0,x1-x0),np.float32)
    for mark in tracks(seed,gate) if marks is None else marks:
        half=mark.length_mm/(2*mm)
        centre=ln*mark.along
        ai=np.flatnonzero(abs(laxis-centre)<half)
        # The bound covers tilt, tiny gate wander and 4.5 local optical sigmas.
        cj=np.flatnonzero(abs(caxis-cn*mark.cross)*mm <
                          abs(mark.tilt)*mark.length_mm/2+.003+mark.sigma_mm*6.)
        if not ai.size or not cj.size:
            continue
        t=(laxis[ai]-centre)/(2*half)+.5
        rng=np.random.default_rng(mark.detail_seed)
        knots=np.linspace(0,1,21)
        variation=PchipInterpolator(knots,rng.uniform(.32,1.,len(knots)))(t)
        wander=PchipInterpolator(np.linspace(0,1,8),rng.uniform(-.0024,.0024,8))(t)
        width=PchipInterpolator(np.linspace(0,1,7),rng.uniform(.58,1.31,7))(t)
        fade=np.clip(np.minimum(t/rng.uniform(.045,.14),(1-t)/rng.uniform(.05,.16)),0,1)
        fade=fade**2*(3-2*fade)
        for at in rng.uniform(.17,.83,int(rng.integers(1,4))):
            variation*=1-rng.uniform(.43,.97)*np.exp(-((t-at)/rng.uniform(.004,.041))**4)
        lateral=(caxis[cj][None,:]-cn*mark.cross)*mm
        delta=lateral-(mark.tilt*mark.length_mm*(t-.5)+wander)[:,None]
        z=delta/(mark.sigma_mm*width[:,None])
        # Asymmetry and shoulder are small; transport scratches are not
        # geometrically perfect strokes or uniformly opaque black/white bars.
        across=np.exp(-.5*z*z)
        across*=np.where(z>=0,np.exp(-.08*z*z),1)
        across=np.where(abs(z)<=4.5,across,0)
        v=(mark.strength*fade*variation)[:,None]*across
        # Area averaging at exact output-pixel edges; crop is an independent raster.
        i0,i1=ai[0]//ss,ai[-1]//ss+1
        j0,j1=cj[0]//ss,cj[-1]//ss+1
        buff=np.zeros(((i1-i0)*ss,(j1-j0)*ss),np.float32)
        buff[np.ix_(ai-i0*ss,cj-j0*ss)]=v
        v=buff.reshape(i1-i0,ss,j1-j0,ss).mean((1,3))
        k=('base','deep','partial').index(mark.kind)
        dst=result[k,i0:i1,j0:j1] if transport=='vertical' else result[k,j0:j1,i0:i1]
        np.maximum(dst,v if transport=='vertical' else v.T,out=dst)
    return result

def apply_scratch(linear, fields):
    """Scene-dependent positive-view approximation, after normal rendering.

    Shallow scattering retains scene colour. Deep dye loss veils the local
    image toward a neutral light value. Partial-layer loss uses a subtle
    warm bias here only as an illustrative example, not a universal hue.
    """
    base,deep,partial=fields
    result=linear*(1-.72*base[...,None])
    result=result+(deep[...,None]*.76)*(.86-result)
    return result+(partial[...,None]*.48)*(np.array([.81,.76,.69],dtype=np.float32)-result)


def oriented_scratch_fields(seed, gate, size, crop=None, *,
                            transport, turns=0, mirror=False, marks=None):
    """Rotate the existing gate; do not regenerate tracks in display space.

    size and transport describe the untransformed film view. turns is clockwise
    quarter turns. mirror is a horizontal display-space flip after rotation.
    crop, when supplied, is a half-open integer box in the transformed view.
    """
    if not isinstance(turns,int) or not 0<=turns<=3:
        raise ValueError("turns must be a clockwise quarter-turn index")
    w,h=size
    ow,oh=(h,w) if turns%2 else (w,h)
    x0,y0,x1,y1=crop if crop is not None else (0,0,ow,oh)
    if not (0<=x0<x1<=ow and 0<=y0<y1<=oh):
        raise ValueError("crop outside oriented gate")
    if mirror:
        x0,x1=ow-x1,ow-x0
    if turns==0:
        roi=x0,y0,x1,y1
    elif turns==1:
        roi=y0,h-x1,y1,h-x0
    elif turns==2:
        roi=w-x1,h-y1,w-x0,h-y0
    else:
        roi=w-y1,x0,w-y0,x1
    fields=scratch_fields(seed,gate,size,roi,transport=transport,marks=marks)
    fields=np.rot90(fields,-turns,axes=(1,2))
    return fields[:,:,::-1] if mirror else fields
