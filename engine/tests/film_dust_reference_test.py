"""Generate film-format proofs and verify crop and resolution independence."""
from pathlib import Path
import argparse
import numpy as np
from PIL import Image, ImageDraw, ImageFont
from film_dust_reference import FORMATS, composite_photo, render_mask

SIZE = (1600, 1067)
SEED = 811


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("photo", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    photo = Image.open(args.photo).convert("RGB")
    photo = photo.resize(SIZE, Image.Resampling.LANCZOS)
    rgb = np.asarray(photo)
    masks = {key: render_mask(SEED, key, SIZE) for key in FORMATS}
    before8 = render_mask(SEED, "super8", SIZE, super8_dense_reference=True)
    assert np.all(masks["super8"] <= before8), "thinning must not move or alter remaining marks"
    assert np.count_nonzero(masks["super8"] > .05) < .5*np.count_nonzero(before8 > .05)
    v8 = render_mask(SEED, "super8", SIZE, volumetric=True)
    p8 = render_mask(SEED, "super8", SIZE, volumetric=True, component="particles")
    f8 = render_mask(SEED, "super8", SIZE, volumetric=True, component="fibres")
    assert np.any(f8) and np.all(v8 + 1e-7 >= np.maximum(p8, f8))
    assert np.all(v8 <= p8 + f8 + 1e-7)
    assert not np.array_equal(v8, masks["super8"])
    yy, xx = np.unravel_index(np.argmax(f8), f8.shape)
    x0, x1 = max(0,xx-43), min(SIZE[0],xx+43)
    y0, y1 = max(0,yy-37), min(SIZE[1],yy+37)
    assert np.array_equal(v8[y0:y1,x0:x1], render_mask(
        SEED, "super8", SIZE, (x0,y0,x1,y1), volumetric=True))
    optical = dict(volumetric=True, irregular_fibre_light=True)
    varied = render_mask(SEED, "super8", SIZE, **optical)
    modified_fibres = render_mask(SEED, "super8", SIZE, component="fibres", **optical)
    assert not np.array_equal(f8, modified_fibres) and np.any(modified_fibres)
    assert np.array_equal(p8, render_mask(SEED, "super8", SIZE, component="particles", **optical))
    assert np.array_equal(varied, render_mask(SEED, "super8", SIZE, **optical))
    assert np.array_equal(varied[y0:y1,x0:x1], render_mask(
        SEED, "super8", SIZE, (x0,y0,x1,y1), **optical))
    bm, bc, bf = render_mask(SEED, "super8", SIZE, core_fields=True, **optical)
    assert np.array_equal(bm, varied) and np.any(bc) and np.any(bf)
    assert np.max(bc) <= .92 + 1e-6
    y,x=np.unravel_index(np.argmax(bc),bc.shape)
    x0,x1=max(0,x-20),min(SIZE[0],x+21)
    y0,y1=max(0,y-20),min(SIZE[1],y+21)
    c8=render_mask(SEED,"super8",SIZE,(x0,y0,x1,y1),core_fields=True,**optical)
    for full, crop in zip((bm,bc,bf),c8):
        assert np.array_equal(full[y0:y1,x0:x1],crop)
    rgb8=rgb[y0:y1,x0:x1]
    neutral=composite_photo(rgb8,c8[0],opaque=c8[1],linear=True)
    plain=composite_photo(rgb8,c8[0],linear=True)
    cool=composite_photo(rgb8,c8[0],opaque=c8[1],cool_rim=c8[2],linear=True)
    assert np.any(neutral>plain) and not np.any(neutral<plain)
    assert np.array_equal(neutral[c8[2]==0],cool[c8[2]==0])
    cm, cc, cf = render_mask(SEED,"super8",SIZE,core_fields=True,
                             continuous_optics=True,**optical)
    assert np.array_equal(cm,bm)
    assert np.any(cc) and np.any(cf)
    assert np.max(cc) < .94 and np.max(cf) <= .14+1e-6
    assert np.count_nonzero(cf>.012)<np.count_nonzero(bf>.012)
    yy,xx=np.unravel_index(np.argmax(cf),cf.shape)
    x0,x1=max(0,xx-12),min(SIZE[0],xx+13)
    y0,y1=max(0,yy-12),min(SIZE[1],yy+13)
    for full,crop in zip((cm,cc,cf),render_mask(
        SEED,"super8",SIZE,(x0,y0,x1,y1),core_fields=True,continuous_optics=True,**optical
    )):
        assert np.array_equal(full[y0:y1,x0:x1],crop)
    settings = dict(core_fields=True, varied_optics=True, **optical)
    vm, va, vf = render_mask(SEED, "super8", SIZE, **settings)
    assert np.array_equal(vm, bm), "optics must not advance the geometry RNG"
    from scipy.ndimage import maximum_filter
    peaks = va[(maximum_filter(va, size=9) == va) & (va > .03)]
    for lo, hi in ((.1, .3), (.3, .5), (.5, .72), (.72, .97)):
        assert np.any((peaks > lo) & (peaks < hi)), ("missing opacity range", lo, hi)
    assert np.any(vf) and np.max(vf) <= .14+1e-6
    y,x = np.unravel_index(np.argmax(vf), vf.shape)
    box = max(0,x-8),max(0,y-8),min(SIZE[0],x+9),min(SIZE[1],y+9)
    x0,y0,x1,y1 = box
    for full,tile in zip((vm,va,vf),render_mask(SEED, "super8", SIZE, box, **settings)):
        assert np.array_equal(full[y0:y1,x0:x1],tile)
    newer = composite_photo(rgb, vm, opaque=va, cool_rim=vf, unified_transmission=True)
    off = (va == 0) & (vf == 0)
    assert np.array_equal(rgb[off], newer[off])
    # The optional placement model must rasterize the same gate for a crop.
    sp = dict(settings, spatial_variation=True)
    localized = render_mask(SEED, "super8", SIZE, **sp)
    again = render_mask(SEED, "super8", SIZE, **sp)
    assert all(np.array_equal(a, b) for a, b in zip(localized, again))
    assert not np.array_equal(localized[1], va)
    assert not np.array_equal(localized[1], render_mask(SEED+1,"super8",SIZE,**sp)[1])
    y,x = np.unravel_index(np.argmax(localized[1]),localized[1].shape)
    x0,y0,x1,y1 = max(x-22,0),max(y-22,0),min(x+23,SIZE[0]),min(y+23,SIZE[1])
    for full,tile in zip(localized,render_mask(SEED,"super8",SIZE,(x0,y0,x1,y1),**sp)):
        assert np.array_equal(full[y0:y1,x0:x1],tile)
    relaxed = render_mask(SEED, "super8", SIZE, super8_light_dust=True, **sp)
    assert all(np.all(a <= b) for a,b in zip(relaxed, localized)), "only remove marks"
    assert np.count_nonzero(relaxed[1] > .05) < np.count_nonzero(localized[1] > .05)
    lighter = render_mask(SEED, "super8", SIZE, super8_lighter_dust=True, **sp)
    assert all(np.all(a <= b) for a,b in zip(lighter, relaxed))
    assert np.count_nonzero(lighter[1] > .05) < np.count_nonzero(relaxed[1] > .05)
    fibre_opts = dict(sp, component="fibres")
    for a,b in zip(render_mask(SEED, "super8", SIZE, super8_lighter_dust=True, **fibre_opts),
                   render_mask(SEED, "super8", SIZE, super8_light_dust=True, **fibre_opts)):
        assert np.array_equal(a,b), "extra thinning must not change fibres"
    baseline = masks["35mm"]
    assert np.array_equal(baseline, render_mask(SEED, "35mm", SIZE, super8_light_dust=True))
    assert np.array_equal(baseline, render_mask(SEED, "35mm", SIZE))
    assert not np.array_equal(baseline, render_mask(SEED+1, "35mm", SIZE))
    assert all(np.any(mask) and np.isfinite(mask).all() for mask in masks.values())
    assert np.array_equal(composite_photo(rgb, np.zeros(baseline.shape)), rgb)

    for key, m in masks.items():
        # Pick a tile intersecting a visible mark, so zero masks cannot pass.
        yy, xx = np.unravel_index(np.argmax(m), m.shape)
        x0, x1 = max(0,xx-40), min(SIZE[0],xx+40)
        y0, y1 = max(0,yy-35), min(SIZE[1],yy+35)
        crop = render_mask(SEED, key, SIZE, (x0,y0,x1,y1))
        assert np.array_equal(m[y0:y1,x0:x1],crop), (key, "independent crop changed masks")
        pixels = rgb[y0:y1,x0:x1]
        expected = np.rot90(composite_photo(pixels,crop),-1)
        rotated = composite_photo(np.rot90(pixels,-1), np.rot90(crop,-1))
        assert np.array_equal(expected, rotated), (key, "rotation order changed pixels")

    w,h = SIZE
    large = render_mask(SEED,"35mm",(3*w,3*h))
    decimated = large.reshape(h,3,w,3).mean((1,3))
    delta = np.max(np.abs(decimated-baseline))
    assert delta < 1e-6, ("4800-to-1600 coverage drift", delta)
    # Save each full view as one panel; never scale marks independently to
    # improve the presentation. Each crop is from the same final pixels.
    board = Image.new("RGB",(1920,1325),"#171613")
    d = ImageDraw.Draw(board)
    font = ImageFont.load_default(size=24)
    d.text((18,12),"Same photo   /   Procedural dust, debris and fibres by format",font=font,fill="#eeeae3")
    d.text((18,47),"Sizes follow the film gate. Densities are tuned defaults. No scratches.",font=ImageFont.load_default(size=17),fill="#bcb7ae")
    variants = [(key,Image.fromarray(composite_photo(rgb, mask))) for key,mask in masks.items()]
    for j,(key,image) in enumerate(variants):
        x,y=18+j%3*632,98+j//3*614
        d.text((x,y-26),key.upper(),font=font,fill="#eeeae3")
        board.paste(image.resize((616,411),Image.Resampling.LANCZOS),(x,y))
        m=masks[key]
        yy,xx=np.unravel_index(np.argmax(m),m.shape)
        x0=max(0,min(w-310,int(xx)-155))
        y0=max(0,min(h-72,int(yy)-36))
        d.text((x,y+419),"Detail (selected per format), 2x",font=ImageFont.load_default(size=16),fill="#bcb7ae")
        board.paste(image.crop((x0,y0,x0+308,y0+72)).resize((616,144),Image.Resampling.LANCZOS),(x,y+443))
    board.save(args.output/"silverphase-dust-formats.jpg",quality=95,subsampling=0)
    # Exact same physical crop, with an independently rasterized 4,800-wide
    # mask; no upscaling of the preview mask.
    yy,xx=np.unravel_index(np.argmax(baseline),baseline.shape)
    x0=max(0,min(w-280,int(xx)-140))
    y0=max(0,min(h-166,int(yy)-83))
    box=(x0,y0,x0+280,y0+166)
    proof = Image.new("RGB",(1780,425),"#171613")
    for j,(name,mask) in enumerate((("Off",np.zeros_like(baseline)),("1,600 px native",baseline),("4,800 px native, reduced",decimated))):
        x=14+j*586
        ImageDraw.Draw(proof).text((x,15),name,font=font,fill="#eeeae3")
        tile=Image.fromarray(composite_photo(rgb,mask)).crop(box)
        proof.paste(tile.resize((560,332),Image.Resampling.LANCZOS),(x,60))
    proof.save(args.output/"silverphase-dust-resolution.jpg",quality=95,subsampling=0)
    print(f"PASS six gates; seed isolation, mask off, crop and rotation; maximum 1600/4800 coverage delta {delta:.2g}")


if __name__ == "__main__":
    main()
