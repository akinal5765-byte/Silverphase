"""Run the full-frame offline film-damage matrix without native App dependencies."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import shift as image_shift
from film_dust_reference import composite_photo, render_mask
from film_dust_gauge_proof import OPTS, resize_float
from film_scratch_reference import apply_scratch, scratch_fields, tracks
from film_scratch_proof import display, sheet

# Axis choices are part of this fixture, not assumptions from photo aspect.
GATES=(("super8","vertical","Super 8"),("16mm","vertical","16 mm"),
       ("35mm","horizontal","35 mm (still example)"),("645","vertical","120 / 645"),
       ("6x6","horizontal","120 / 6x6"),("6x7","horizontal","120 / 6x7"))
SIZES=((1200,800),(2592,1728),(4800,3200))
DUST_SEED=811

def window(a, width=320, height=120, rank=0):
    if rank:
        i=np.argmax(a)
        space=a.copy()
        yy,xx=np.unravel_index(i,a.shape)
        space[max(0,yy-100):yy+101,max(0,xx-130):xx+131]=0
        if np.any(space): a=space
    y,x=np.unravel_index(np.argmax(a),a.shape)
    # Snap to 50px grid so edges align across all three output sizes.
    x0=int(np.clip(round((x-width/2)/50)*50,0,1200-width))
    y0=int(np.clip(round((y-height/2)/50)*50,0,800-height))
    return x0,y0,x0+width,y0+height

def box_at(base,size):
    w,h=size
    x0,y0,x1,y1=base
    return (round(x0*w/1200),round(y0*h/800),
            round(x1*w/1200),round(y1*h/800))

def aligned_coverage(field,size):
    w,h=size
    if w==1200: return field
    if w==4800: return field.reshape(800,4,1200,4).mean((1,3))
    return resize_float(field,(1200,800))

def local_offset(reference,other):
    y,x=np.unravel_index(np.argmax(reference),reference.shape)
    box=np.s_[max(0,y-6):y+7,max(0,x-6):x+7]
    if not np.any(reference[box]):
        return 0.
    # Match the small area of visible trace; a faint subpixel line needn't
    # select the same integer pixel as its peak at an unrelated sample grid.
    a=reference[box].astype(np.float64)
    local=other[max(0,y-8):y+9,max(0,x-8):x+9].astype(np.float64)
    inner=np.s_[max(0,y-6)-max(0,y-8):min(reference.shape[0],y+7)-max(0,y-8),
                max(0,x-6)-max(0,x-8):min(reference.shape[1],x+7)-max(0,x-8)]
    def score(dx,dy):
        c=image_shift(local,(dy,dx),order=1,prefilter=False,mode="constant")[inner]
        return float((a*c).sum()/(max(1e-12,np.linalg.norm(a)*np.linalg.norm(c))))
    values=[(score(dx,dy),dx,dy) for dx in (-1.,-.5,0.,.5,1.) for dy in (-1.,-.5,0.,.5,1.)]
    best=max(values)
    # In a nearly uniform direction, do not require a particular coordinate.
    if score(0.,0.) > best[0]-.012:
        return 0.
    return float(np.hypot(best[1],best[2]))

def fixture_seed(gate):
    # Identical across target sizes. May vary between gauges: choose the
    # first seed containing a non-edge base mark so all gauges can be judged.
    return next(seed for seed in range(100,1000)
                if any(m.kind=='base' and .15<m.cross<.85 and .15<m.along<.85
                       for m in tracks(seed,gate)))

def main():
    p=argparse.ArgumentParser()
    p.add_argument("plate",type=Path);p.add_argument("out",type=Path)
    args=p.parse_args();args.out.mkdir(parents=True,exist_ok=True)
    src=Image.open(args.plate).convert("RGB")
    full,t=sheet((1500,1625),"Film damage / six gauges",
                 "Dust and scratches together. All shown from independent 4800 px-wide outputs.")
    detail=[]
    for group in ("A","B"):
        detail.append(sheet((1510,1335),"Preview and output / group "+group,
             "Same seed and area across each row. Top: scratch detail. Bottom: dust detail."))
    logs=[]
    for i,(gate,axis,name) in enumerate(GATES):
        ss=fixture_seed(gate)
        offseed=next(seed for seed in range(1000) if not tracks(seed,gate))
        assert not np.any(scratch_fields(offseed,gate,(360,240),transport=axis))
        # Changing a seed or turning scratches off cannot affect the dust input.
        refdu=refscr=None
        for j,size in enumerate(SIZES):
            w,h=size
            photo=src.resize(size,Image.Resampling.LANCZOS)
            dust=render_mask(DUST_SEED,gate,size,**OPTS)
            scr=scratch_fields(ss,gate,size,transport=axis)
            grain=composite_photo(np.asarray(photo),dust[0],opaque=dust[1],
                         cool_rim=dust[2],linear=True,unified_transmission=True)
            combined=apply_scratch(grain,scr)
            assert np.any(scr) and np.any(dust[1])
            unchanged=(scr.max(axis=0)==0)
            assert np.array_equal(grain[unchanged],combined[unchanged])
            output=display(combined)
            del photo,grain,combined,unchanged
            ad=aligned_coverage(dust[1],size)
            ass=np.stack([aligned_coverage(x,size) for x in scr])
            if j==0:
                refdu,refscr=ad,ass
                scratch_roi=window(refscr.max(axis=0))
                dust_roi=window(refdu)
            else:
                ed=float(np.max(abs(refdu-ad)))
                es=float(np.max(abs(refscr-ass)))
                if j==2:
                    assert ed<3e-7 and es<3e-7,(gate,ed,es)
                rec={"gate":gate,"width":w,"dust_max":ed,"scratch_max":es,
                     "dust_mean":float(np.mean(abs(refdu-ad))),
                     "scratch_mean":float(np.mean(abs(refscr-ass)))}
                if j==1:
                    rec["dust_local_offset"]=local_offset(refdu,ad)
                    a,b=refscr.max(axis=0),ass.max(axis=0)
                    rec["scratch_local_offset"]=local_offset(a,b)
                    # Limits are for these fixtures, not a global guarantee
                    # about every seed or about the native renderer.
                    assert rec["dust_mean"]<.014 and rec["scratch_mean"]<.009
                    assert rec["dust_local_offset"]<=1.0 and rec["scratch_local_offset"]<=1.0
                logs.append(rec)
            y=99+i%3*406; x=22+j*495
            board,dt=detail[i//3]
            dt(x,y,f"{name} / {w} px",23)
            for k,b in enumerate((scratch_roi,dust_roi)):
                tile=output.crop(box_at(b,size))
                board.paste(tile.resize((448,168),Image.Resampling.BICUBIC),(x,y+35+k*177))
            if j==2:
                px=22+i%2*744;py=102+(i//2)*502
                t(px,py,name+"  /  "+axis+" feed",23)
                full.paste(output.resize((715,477),Image.Resampling.LANCZOS),(px,py+34))
            del output,dust,scr,ad,ass
            print(f"PASS {gate} {w}px seed {ss}, explicit {axis}",flush=True)
    # Mark-free / off is an exact no-op in linear RGB.
    ramp=np.random.default_rng(1).random((14,16,3),dtype=np.float32)
    assert np.array_equal(ramp,apply_scratch(ramp,np.zeros((3,14,16),np.float32)))
    full.save(args.out/"Silverphase-film-damage-six-gauges.png",compress_level=5)
    for n,(board,_) in enumerate(detail):
        board.save(args.out/f"Silverphase-film-damage-resolutions-{chr(65+n)}.png",compress_level=5)
    (args.out/"matrix-metrics.json").write_text(json.dumps(logs,indent=2)+"\n")

if __name__=="__main__":
    main()
