"""Offline Silverphase film-gate and output-size proof (Pillow/NumPy/SciPy)."""
from pathlib import Path
import argparse

import numpy as np
from PIL import Image, ImageDraw, ImageFont

from film_dust_reference import FORMATS, composite_photo, render_mask

OPTS = dict(core_fields=True, volumetric=True, irregular_fibre_light=True,
            varied_optics=True, spatial_variation=True, calibrated_gauges=True)
NAMES = ("Super 8", "16 mm", "35 mm", "120 / 645", "120 / 6x6", "120 / 6x7")
SEED = 811

def picture(plate, fields):
    return Image.fromarray(composite_photo(np.asarray(plate), fields[0],
                           opaque=fields[1], cool_rim=fields[2],
                           unified_transmission=True))

def thumb_canvas(size, title, subtitle):
    board = Image.new("RGB", size, "#171614")
    draw = ImageDraw.Draw(board)
    def label(x,y,value,n=22):
        draw.text((x,y), value, font=ImageFont.load_default(size=n), fill="#f0eae0")
    label(24, 12, title, 34)
    label(24, 61, subtitle, 21)
    return board, label

def resize_float(a, size):
    return np.asarray(Image.fromarray(a).resize(size, Image.Resampling.BOX))

def main():
    p=argparse.ArgumentParser()
    p.add_argument("plate",type=Path)
    p.add_argument("output",type=Path)
    args=p.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    plate=Image.open(args.plate).convert("RGB")
    size=(1200,800)
    small=plate.resize(size,Image.Resampling.LANCZOS)
    board,label=thumb_canvas((1540,1210),"Film dust across six film gates",
        "Same 3:2 framing and seed. Bottom of each panel: the same crop, shown at 2x.")
    reference={}
    rendered=[]
    alpha=[]
    for key in FORMATS:
        fields=render_mask(SEED,key,size,**OPTS)
        rendered.append(picture(small,fields))
        alpha.append(fields[1])
    # Select one shared region with visible marks from multiple formats.
    # All six panels are cropped to the exact same image coordinates.
    def score(x,y):
        values=[np.sum(a[y:y+62,x:x+244]>.075) for a in alpha]
        return (sum(min(12,int(v)) for v in values), sum(v>0 for v in values))
    rx,ry=max(((x,y) for x in range(35,921,30) for y in range(35,710,24)),
              key=lambda p:score(*p))
    region=rx,ry,rx+244,ry+62
    for i,(key,name) in enumerate(zip(FORMATS,NAMES)):
        a=alpha[i]
        if key=="super8":
            prior=render_mask(SEED,key,size,**(OPTS|dict(calibrated_gauges=False,super8_lighter_dust=True)))
            assert np.array_equal(a,prior[1])
            assert np.array_equal(np.asarray(rendered[i]), np.asarray(picture(small,prior)))
        assert np.isfinite(a).all() and np.any(a)
        out=rendered[i]
        x,y=24+(i%3)*502,103+(i//3)*548
        label(x,y,name,28)
        full=out.resize((480,320),Image.Resampling.LANCZOS)
        ImageDraw.Draw(full).rectangle(tuple(round(v*.4) for v in region),outline="#c9ae70",width=1)
        board.paste(full,(x,y+39))
        x0,y0,x1,y1=region
        board.paste(out.crop(region).resize((488,124),Image.Resampling.BICUBIC),(x,y+374))
        print(key, "alpha>0.075 area", int(np.count_nonzero(a>.075)),flush=True)
        if key in ("super8","35mm","6x7"):
            reference[key]=a
    board.save(args.output/"Silverphase-dust-six-gates.png",compress_level=5)

    b,label=thumb_canvas((1540,1130),"Same marks, different output sizes",
        "Each row shows the same area at equal zoom. Each mask was rasterized independently.")
    canvas_sizes=((1200,800),(2592,1728),(4800,3200))
    for i,(key,name) in enumerate((("super8","Super 8"),("35mm","35 mm"),("6x7","120 / 6x7"))):
        # Fixed normalized 1/6 × 1/8 aperture; choose the brightest positive
        # detail, then snap to a shared lattice for exact bounds at each size.
        a=reference[key]
        yy,xx=np.unravel_index(np.argmax(a),a.shape)
        gx=int(np.clip(round((xx-100)/50),0,20))
        gy=int(np.clip(round((yy-50)/50),0,14))
        rows=[]
        for j,(w,h) in enumerate(canvas_sizes):
            x0=(gx*w)//24; y0=(gy*h)//16
            x1=((gx+4)*w)//24; y1=((gy+2)*h)//16
            rect=x0,y0,x1,y1
            fields=render_mask(SEED,key,(w,h),rect,**OPTS)
            if j==0:
                assert np.array_equal(fields[1],a[y0:y1,x0:x1])
            # Render the same image coordinates before downsampling for display.
            bg=plate.resize((x1-x0,y1-y0),Image.Resampling.LANCZOS,
                            box=(x0/w*plate.width,y0/h*plate.height,
                                 x1/w*plate.width,y1/h*plate.height))
            out=picture(bg,fields)
            x,y=24+j*502,105+i*339
            label(x,y,f"{name}  /  {w} px wide",23)
            b.paste(out.resize((480,240),Image.Resampling.BICUBIC),(x,y+42))
            rows.append(resize_float(fields[1],(200,100)))
        assert np.array_equal(rows[0],rows[2]) or np.max(abs(rows[0]-rows[2]))<2e-7
        ma=float(np.mean(abs(rows[0]-rows[1])))
        print(f"{key}: 1200-to-4800 matched; 2592 mean opacity difference {ma:.5f}",flush=True)
        # Local opacity-weighted centre of the strongest mark, in 1200px
        # reference coordinates. Differences in antialiasing need not be zero.
        ry,rx=np.unravel_index(np.argmax(rows[0]),rows[0].shape)
        x0,x1=max(0,rx-5),min(200,rx+6)
        y0,y1=max(0,ry-5),min(100,ry+6)
        Y,X=np.mgrid[y0:y1,x0:x1]
        def center(row):
            a=row[y0:y1,x0:x1]
            return np.array([(a*X).sum(),(a*Y).sum()])/a.sum()
        shift=np.linalg.norm(center(rows[0])-center(rows[1]))
        print(f"{key}: strongest mark centre shift {shift:.3f} reference pixels",flush=True)
        assert ma < .01 and shift < 1.
    b.save(args.output/"Silverphase-dust-output-sizes.png",compress_level=5)

if __name__=="__main__":
    main()
