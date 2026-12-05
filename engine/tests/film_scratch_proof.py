"""Render full photo A/B, optical triptych, and test geometry contracts."""
from dataclasses import replace
from pathlib import Path
import argparse
import numpy as np
from PIL import Image,ImageDraw,ImageFont
from film_dust_reference import render_mask,composite_photo
from film_scratch_reference import scratch_fields,tracks,apply_scratch

def display(v):
    x=np.where(v<=.0031308,12.92*v,1.055*v**(1/2.4)-.055)
    return Image.fromarray(np.rint(np.clip(x,0,1)*255).astype(np.uint8))

def sheet(size,title,subtitle):
    im=Image.new("RGB",size,"#171614"); draw=ImageDraw.Draw(im)
    def t(x,y,s,px=22):
        draw.text((x,y),s,font=ImageFont.load_default(size=px),fill="#f0eae0")
    t(22,12,title,34);t(22,59,subtitle,20)
    return im,t

def main():
    p=argparse.ArgumentParser()
    p.add_argument("plate",type=Path);p.add_argument("out",type=Path)
    args=p.parse_args();args.out.mkdir(parents=True,exist_ok=True)
    photo=Image.open(args.plate).convert("RGB")
    w,h=1200,800
    rgb=np.asarray(photo.resize((w,h),Image.Resampling.LANCZOS))
    dust=render_mask(811,"super8",(w,h),core_fields=True,volumetric=True,
         irregular_fibre_light=True,varied_optics=True,spatial_variation=True,
         calibrated_gauges=True)
    clean=composite_photo(rgb,np.zeros((h,w),np.float32),linear=True)
    dusty=composite_photo(rgb,dust[0],opaque=dust[1],cool_rim=dust[2],
                           linear=True,unified_transmission=True)
    assert np.array_equal(apply_scratch(dusty,np.zeros((3,h,w))),dusty)
    # Pick the first seeded screen example that shows a shallow and deep mark
    # (not all seeds generate both). Keep away from frame edges for this proof.
    seed=next(k for k in range(100,1000) if {'base','deep'}.issubset(
        {m.kind for m in tracks(k,"super8")}) and all(.10<m.cross<.9 for m in tracks(k,"super8")))
    f=scratch_fields(seed,"super8",(w,h),transport="vertical")
    assert np.any(f[0]) and np.any(f[1])
    real=apply_scratch(dusty,f)
    off=np.max(f,axis=0)==0
    assert np.array_equal(real[off],dusty[off])
    combined=display(real)
    combined.save(args.out/"Silverphase-Super8-dust-and-scratches.png",compress_level=5)
    b,t=sheet((1500,1138),"Super 8 / first transport-scratch trial",
              f"Seed {seed} shows both polarities. Dust is unchanged; scratches follow the film-advance axis.")
    views=(("CLEAN",display(clean)),("SCRATCHES ONLY",display(apply_scratch(clean,f))),
           ("DUST ONLY",display(dusty)),("DUST + SCRATCHES",combined))
    for i,(name,view) in enumerate(views):
        x=22+(i%2)*738; y=100+(i//2)*513
        t(x,y,name,24); b.paste(view.resize((718,479),Image.Resampling.LANCZOS),(x,y+31))
    b.save(args.out/"Silverphase-Super8-scratches-ab.png",compress_level=5)
    # Same geometry and same underlying RGB in each diagnostic panel. First
    # test uses the untouched generated dark track with visible crop bounds.
    m=next(i for i in tracks(seed,"super8") if i.kind=='base')
    px=int(w*m.cross);py=int(h*m.along)
    x0,y0=max(0,min(w-140,px-70)),max(0,min(h-180,py-90))
    box=x0,y0,x0+140,y0+180
    cut=scratch_fields(seed,"super8",(w,h),box,transport="vertical")
    assert np.array_equal(f[:,y0:y0+180,x0:x0+140],cut)
    exported=scratch_fields(seed,"super8",(w*4,h*4),tuple(v*4 for v in box),transport="vertical")
    reduced=exported.reshape(3,180,4,140,4).mean((2,4))
    assert np.max(abs(reduced-cut))<2e-7
    demo=replace(m,cross=.5,along=.5,length_mm=.67,sigma_mm=.0027,strength=.90)
    flat=np.broadcast_to(np.array([.40,.13,.225],np.float32),(180,140,3))
    b,t=sheet((1440,694),"Why a scratch can look dark, pale or tinted",
              "Same diagnostic groove and base colour, 3x crop. Colour examples are approximations.")
    for i,(kind,name) in enumerate((('base','Surface scatter'),('deep','Deep dye loss'),('partial','Partial layer loss'))):
        x=22+i*473
        t(x,105,name,27)
        # Mark centred in the original gate, then rasterize the shared ROI.
        f2=scratch_fields(seed,"super8",(w,h),(530,310,670,490),transport="vertical",marks=[replace(demo,kind=kind)])
        out=apply_scratch(flat,f2)
        if kind=='base': assert np.any(out<flat) and np.all(out<=flat)
        if kind=='deep': assert np.any(out>flat) and np.min(out[...,0]-out[...,1]) < .27
        b.paste(display(out).resize((420,540),Image.Resampling.BICUBIC),(x,141))
    b.save(args.out/"Silverphase-scratch-tone-detail.png",compress_level=5)

    # Confirm the explicit transport axis changes orientation, independently
    # from the photo and size; no requirement that all gauges use one axis.
    for axis in ('vertical','horizontal'):
        arr=scratch_fields(0,"super8",(600,600),transport=axis,marks=[demo])[0]
        yy,xx=np.where(arr>.04)
        assert (np.ptp(yy)>8*np.ptp(xx)) if axis=='vertical' else (np.ptp(xx)>8*np.ptp(yy))
    print(f"PASS seed {seed}: exact crop, 1200/4800 coverage, separate dark/neutral responses, and explicit axes")

if __name__=="__main__":
    main()
