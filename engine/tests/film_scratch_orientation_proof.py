"""Offline proof of film-relative scratch placement and independent crop rendering."""
from dataclasses import replace
from pathlib import Path
import argparse

import numpy as np
from PIL import Image

from film_dust_reference import composite_photo
from film_scratch_proof import display, sheet
from film_scratch_reference import apply_scratch, oriented_scratch_fields, scratch_fields, tracks


def rotate(image, turns, mirror=False):
    out=np.rot90(image,-turns,axes=(0,1))
    return out[:,::-1] if mirror else out


def box_around(field,width,height):
    y,x=np.unravel_index(np.argmax(field),field.shape)
    h,w=field.shape
    x0=int(np.clip(x-width//2,0,w-width))
    y0=int(np.clip(y-height//2,0,h-height))
    return x0,y0,x0+width,y0+height


def verify():
    total=0
    # Unequal dimensions and rising offsets ensure transpose, reversal,
    # half-open edges, and noncentral crops are all exercised.
    w,h=384,256
    for gate in ("super8","16mm","35mm","645","6x6","6x7"):
        for axis in ("vertical","horizontal"):
            seed=next(s for s in range(50) if tracks(s,gate))
            full=scratch_fields(seed,gate,(w,h),transport=axis)
            for q in range(4):
                for m in (False,True):
                    expected=np.stack([rotate(f,q,m) for f in full])
                    actual=oriented_scratch_fields(seed,gate,(w,h),transport=axis,turns=q,mirror=m)
                    assert np.array_equal(expected,actual)
                    y,x=np.unravel_index(np.argmax(actual.max(axis=0)),actual.shape[1:])
                    sh,sw=actual.shape[1:]
                    box=max(0,x-11),max(0,y-17),min(sw,x+24),min(sh,y+12)
                    a,b,c,d=box
                    assert np.any(actual[:,b:d,a:c])
                    tile=oriented_scratch_fields(seed,gate,(w,h),box,transport=axis,turns=q,mirror=m)
                    assert np.array_equal(tile,actual[:,b:d,a:c])
                    total+=1
    # Test aligned target-size sampling through a non-central rotated/mirrored tile.
    q=1;m=True
    small=oriented_scratch_fields(100,"super8",(1200,800),transport="vertical",turns=q,mirror=m)
    box=box_around(small.max(axis=0),180,150)
    x0,y0,x1,y1=box
    export=oriented_scratch_fields(100,"super8",(4800,3200),tuple(v*4 for v in box),
                                   transport="vertical",turns=q,mirror=m)
    reduced=export.reshape(3,150,4,180,4).mean((2,4))
    delta=np.max(abs(reduced-small[:,y0:y1,x0:x1]))
    assert delta<2e-7
    print(f"PASS {total} orientation/crop cases and independent 1200/4800 tile coverage ({delta:.2g})",flush=True)


def main():
    p=argparse.ArgumentParser()
    p.add_argument("plate",type=Path);p.add_argument("out",type=Path)
    args=p.parse_args(); args.out.mkdir(parents=True,exist_ok=True)
    verify()
    w,h=1200,800
    img=Image.open(args.plate).convert("RGB").resize((w,h),Image.Resampling.LANCZOS)
    lin=composite_photo(np.asarray(img),np.zeros((h,w),np.float32),linear=True)
    f=scratch_fields(100,"super8",(w,h),transport="vertical")
    a,b,c,d=box_around(f[1],180,180)
    # Forward transform the exact same square and its central subregion.
    rbox=h-d,a,h-b,c
    xa,ya,xb,yb=rbox
    trim=xa+24,ya+36,xb-24,yb-36
    board,t=sheet((1510,661),"Same Super 8 scratch: rotate, then crop",
                  "The camera/film gate determines the axis. The screen does not.")
    for i,(label,q,box) in enumerate((("Upright gate",0,(a,b,c,d)),
                                     ("Same pixels, 90 degrees",1,rbox),
                                     ("Rotated + cropped",1,trim))):
        x0,y0,x1,y1=box
        region=rotate(lin,q)[y0:y1,x0:x1]
        marks=oriented_scratch_fields(100,"super8",(w,h),box,transport="vertical",turns=q)
        out=display(apply_scratch(region,marks))
        x,y=22+i*496,112
        t(x,y,label,25)
        # Same pixel scale in all three panels. The crop gets a smaller image,
        # not a stretched image or a fresh scratch at the centre.
        z=2.6
        a1=round(out.width*z);b1=round(out.height*z)
        board.paste(out.resize((a1,b1),Image.Resampling.BICUBIC),
                    (x+(468-a1)//2,156+(468-b1)//2))
    board.save(args.out/"Silverphase-scratch-follows-film.png",compress_level=5)

    board,t=sheet((1510,645),"Film advance is not image orientation",
                  "Same upright 3:2 photo. These are simulated transport choices, not inferred camera metadata.")
    for i,(gate,axis,name) in enumerate((("35mm","horizontal","35 mm / horizontal example"),
                                        ("6x6","vertical","120 / vertical feed"),
                                        ("6x6","horizontal","120 / horizontal feed"))):
        # Diagnostic sample for direction, not a claim about frequency.
        seed=next(k for k in range(100,1000) if any(m.kind=="deep" for m in tracks(k,gate)))
        mark=next(m for m in tracks(seed,gate) if m.kind=="deep")
        def normalized_bounds(n,major):
            center=round(n*major)
            return center-70,center+70
        ow,oh=4800,3200
        xx,yy=.78,.125
        ax,bx=normalized_bounds(xx,ow)
        ay,by=normalized_bounds(yy,oh)
        across,along=(xx,yy) if axis=="vertical" else (yy,xx)
        mark=replace(mark,along=along,cross=across,sigma_mm=.0028,strength=.90)
        fields=scratch_fields(seed,gate,(ow,oh),(ax,ay,bx,by),transport=axis,marks=[mark])
        back=img.resize((140,140),Image.Resampling.LANCZOS,
                        box=(ax*w/ow,ay*h/oh,bx*w/ow,by*h/oh))
        back_lin=composite_photo(np.asarray(back),np.zeros((140,140),np.float32),linear=True)
        xf,yf=22+i*496,112
        t(xf,yf,name,23)
        crop=display(apply_scratch(back_lin,fields))
        board.paste(crop.resize((420,420),Image.Resampling.BICUBIC),(xf,156))
        t(xf,594,"3x detail / 4800 px target",19)
    board.save(args.out/"Silverphase-scratch-transport-axes.png",compress_level=5)

if __name__=="__main__":
    main()
