"""Offline geometry proof for procedurally generated film debris.

Requires Python, Pillow, NumPy and SciPy; not used by app renders.
No photographed textures, and no scratch model in this proof.
"""
import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt, gaussian_filter
from scipy.interpolate import PchipInterpolator, CubicSpline

# Nominal image gates in mm (art-directed test presets, not stock measurements).
# A 3:2 photo uses the largest centred 3:2 window that fits each gate.
FORMATS = {
    "super8": (5.8, 4.0, 1090, 8, 2, 8),
    "16mm": (10.26, 7.49, 1510, 10, 3, 16),
    "35mm": (36.0, 24.0, 2650, 16, 5, 35),
    "645": (56.0, 41.5, 3150, 18, 5, 645),
    "6x6": (56.0, 56.0, 3300, 19, 5, 606),
    "6x7": (69.0, 56.0, 3450, 20, 6, 607),
}
OPTICAL_WIDTH = 1600.0
# Art-directed counts for the procedural proof, not measured film properties.
# Smaller marks on larger gates can be more numerous without appearing heavier.
GAUGE_DUST_TRIAL = {
    "16mm": (215, 5), "35mm": (420, 6),
    "645": (520, 7), "6x6": (560, 7), "6x7": (620, 8),
}

def spatial_debris_sites(seed, salt, count):
    """Trial: draw from a seeded, gently uneven density over the full gate.

    Sample independent positions conditional on the field. A uniform
    background leaves isolated marks between the broad concentrations.
    Nothing here depends on the image, crop, raster size, or debris shape RNG.
    """
    rng = np.random.default_rng(np.random.SeedSequence([seed, salt, 0xf17d]))
    n = int(rng.integers(4, 8))
    centers = rng.uniform(-.05, 1.05, (n, 2))
    spread = rng.uniform([.048, .070], [.125, .23], (n, 2))
    weight = rng.uniform(.65, 1.45, n)
    bound = .32 + weight.sum()
    sites = rng.random((count, 2))
    remaining = np.flatnonzero(rng.random(count) >= .28)
    while remaining.size:
        xy = rng.random((remaining.size, 2))
        radius2 = np.square((xy[:, None, :] - centers) / spread).sum(axis=2)
        density = .32 + (np.exp(-.5 * radius2) * weight).sum(axis=1)
        accepted = rng.random(len(xy)) * bound < density
        sites[remaining[accepted]] = xy[accepted]
        remaining = remaining[~accepted]
    return sites * [1600., 640.]


def render_mask(seed, format_key, full_size, crop=None, *, super8_dense_reference=False,
                volumetric=False, component="all", irregular_fibre_light=False, core_fields=False,
                continuous_optics=False, varied_optics=False, spatial_variation=False,
                super8_light_dust=False, super8_lighter_dust=False,
                calibrated_gauges=False):
    """Render dust/fibres directly into the target region, no texture input.

    full_size is the uncropped photo size. crop is an integer output rectangle
    in that full raster. Returning a region does not move or re-seed marks.
    """
    if calibrated_gauges and format_key == "super8":
        if super8_dense_reference or super8_light_dust:
            raise ValueError("the calibrated Super 8 preset uses the lighter dust trial")
        super8_lighter_dust = True
    if sum((super8_dense_reference, super8_light_dust, super8_lighter_dust)) > 1:
        raise ValueError("choose only one Super 8 density trial")
    if varied_optics and not core_fields:
        raise ValueError("varied optics requires diagnostic core fields")
    if component not in {"all", "particles", "fibres"}:
        raise ValueError("invalid diagnostic component")
    w, h = full_size
    if min(w,h) < 1:
        raise ValueError("positive output dimensions required")
    cx0,cy0,cx1,cy1 = crop if crop is not None else (0,0,w,h)
    if not (0 <= cx0 < cx1 <= w and 0 <= cy0 < cy1 <= h):
        raise ValueError("crop must be within the full image")
    gw,gh,nd,nf,nlong,salt = FORMATS[format_key]
    # An aspect-preserving centre crop of the nominal physical gate.
    gate_mm = min(gw, gh*w/h)
    scaling = 36.0/gate_mm
    rng=np.random.default_rng(seed if format_key == "35mm" else
                              np.random.SeedSequence([seed,salt]))
    ss=min(6,max(1,int(np.ceil(4800/w))))
    raster_scale=(w/OPTICAL_WIDTH)*ss
    a=np.zeros(((cy1-cy0)*ss,(cx1-cx0)*ss),np.float32)
    # A fixed subset keeps every surviving mark unchanged for the A/B.
    # Do not change other gates or mix edge sharpness into this experiment.
    opaque = np.zeros_like(a) if core_fields else None
    rim = np.zeros_like(a) if core_fields else None
    enabled = True
    dust_keep, fibre_keep = None, None
    if format_key == "super8" and not super8_dense_reference:
        chooser = np.random.default_rng(np.random.SeedSequence([seed, 0x8a862d]))
        dust_keep = set(chooser.choice(nd, 260, replace=False))
        long_fibre = int(chooser.integers(nlong))
        fibre_keep = {long_fibre}
        fibre_keep.update(chooser.choice(np.arange(nlong, nf), 4, replace=False))
        if super8_light_dust or super8_lighter_dust:
            # Thin the already approved layout; no re-seeding, no re-weighting
            # by opacity, and no changes to the remaining marks' shapes.
            thinning = np.random.default_rng(np.random.SeedSequence([seed, salt, 0x8de8]))
            dust_keep = set(thinning.choice(sorted(dust_keep), 160, replace=False))
            short_fibres = sorted(fibre_keep - {long_fibre})
            fibre_keep = {long_fibre, *thinning.choice(short_fibres, 3, replace=False)}
            if super8_lighter_dust:
                # Further thin the 160-mark trial, keeping its exact fibres.
                dust_keep = set(thinning.choice(sorted(dust_keep), 125, replace=False))
    if calibrated_gauges and format_key in GAUGE_DUST_TRIAL:
        n_dust, n_fibres = GAUGE_DUST_TRIAL[format_key]
        chooser = np.random.default_rng(np.random.SeedSequence([seed, salt, 0x627e]))
        dust_keep = set(chooser.choice(nd, n_dust, replace=False))
        long_fibre = int(chooser.integers(nlong))
        short = chooser.choice(np.arange(nlong,nf), n_fibres-1, replace=False)
        fibre_keep = {long_fibre, *short}
    sites = spatial_debris_sites(seed, salt, nd+nf) if spatial_variation else None
    mark_id = 0
    def stamp(x,y,rb,draw):
        sx,sy = (x,y) if sites is None else sites[mark_id]
        px=sx*raster_scale
        py=sy*(h/640.0)*ss
        halo=5.0*raster_scale+3
        radius=rb*raster_scale*scaling+halo
        x0=int(np.floor(px-radius)); y0=int(np.floor(py-radius))
        x1=int(np.ceil(px+radius)); y1=int(np.ceil(py+radius))
        ix0=max(cx0*ss,x0); iy0=max(cy0*ss,y0)
        ix1=min(cx1*ss,x1); iy1=min(cy1*ss,y1)
        # Always call the drawing function so a cropped-out speck
        # consumes exactly the same random values as a visible one.
        if not enabled or ix1<=ix0 or iy1<=iy0:
            draw(ImageDraw.Draw(Image.new("L",(1,1))),lambda xx,yy:(-1,-1))
            return
        p=Image.new("L",(x1-x0,y1-y0))
        draw(ImageDraw.Draw(p),lambda xx,yy:(
            px+(xx-x)*raster_scale*scaling-x0,
            py+(yy-y)*raster_scale*scaling-y0))
        z=np.asarray(p,dtype=np.float32)/255.
        core=gaussian_filter(z,.44*raster_scale,mode="constant")
        glow=gaussian_filter(z,1.05*raster_scale,mode="constant")
        old=core+.20*glow
        if volumetric:
            # Shared depth/focus field for angular debris and narrow fibres.
            # The light/core is not a single uniform opaque silhouette.
            phase=(x*.127+y*.091)%6.2831853
            yy,xx=np.ogrid[:z.shape[0],:z.shape[1]]
            radius_px=max(1.,rb*raster_scale*scaling*.46)
            xx=(xx+x0-px)/radius_px
            yy=(yy+y0-py)/radius_px
            along=xx*np.cos(phase)+yy*np.sin(phase)
            across=-xx*np.sin(phase)+yy*np.cos(phase)
            focus=np.clip(.55+.43*np.tanh(3*along+.78*np.sin(4.1*across+phase))
                          +.12*np.sin(11*along-5*across),.08,.94)
            texture=.84+.24*np.sin(5.2*along+2.6*across+phase)**2
            texture*=.88+.22*np.cos(12.3*along-8.4*across+phase)**2
            field=(z*texture).astype(np.float32)
            sharp=gaussian_filter(field,.16*raster_scale,mode="constant")
            soft=gaussian_filter(field,.78*raster_scale,mode="constant")
            shaped=(sharp*focus+soft*(1-focus)+.09*glow).astype(np.float32)
            energy=shaped.sum()
            if energy > 0:
                shaped *= np.clip(old.sum()/energy,.70,1.40)
            old=shaped
        tile=old[iy0-y0:iy1-y0,ix0-x0:ix1-x0]
        dst=a[iy0-cy0*ss:iy1-cy0*ss,ix0-cx0*ss:ix1-cx0*ss]
        np.maximum(dst,tile,out=dst)
        if varied_optics and z.max() > 0:
            # One transmission field per mark, not a second layer on a
            # translucent stamp. Strength and focal distance are independent.
            optics = np.random.default_rng(np.random.SeedSequence([seed, salt, mark_id, 0xda617]))
            strength = .08+.89*optics.beta(1.45,1.75)
            softness = .23+.64*optics.beta(1.9,2.5)
            phase = optics.uniform(0,2*np.pi)
            yy,xx = np.ogrid[:z.shape[0],:z.shape[1]]
            u=((xx+x0-px)*np.cos(phase)+(yy+y0-py)*np.sin(phase))/raster_scale
            # Transmission varies smoothly through and along the silhouette.
            # A tiny or faint source still cannot turn into a bright dot.
            distance = distance_transform_edt(z>0)/raster_scale
            volume = .52+.48*(-np.expm1(-distance/.91))
            variation = .83+.17*np.sin(u*optics.uniform(.5,1.4)+phase)
            response = np.power(z,.72)*volume*variation
            # Local focus also changes across the same mark without creating
            # a separate outline. Widen the PSF for the out-of-focus side.
            focus = .5+.4*np.tanh(u*.62 + optics.uniform(-1,1))
            near = gaussian_filter(response,softness*raster_scale,mode="constant")
            far = gaussian_filter(response,(softness+.36)*raster_scale,mode="constant")
            footprint = near*focus + far*(1-focus)
            target = strength * (.25+.75*min(1.,float(z.max())/.58)**.8)
            if mark_id >= nd:
                # Fibres are thin and partially resolved: preserve the changes
                # in local transmission instead of normalizing a whole strand
                # into one bright line.
                target *= .72
            tau = -np.log1p(-target)*footprint/(.22+.78*float(footprint.max()))
            solid = -np.expm1(-tau)

            # Colour is an occasional asymmetric residual, proportional to
            # directional edge contrast; dispersed edges and cores stay neutral.
            fringe = np.zeros_like(solid)
            if optics.random() < .17:
                direction = np.arctan2(py-h*ss*.5,px-w*ss*.5)
                fy,fx=np.gradient(solid)
                side=(fx*np.cos(direction)+fy*np.sin(direction))*raster_scale
                edge=np.maximum(side-.075,0)
                fringe = np.minimum(.14,edge*.43)*(1-solid)**1.65
            sl=np.s_[iy0-y0:iy1-y0,ix0-x0:ix1-x0]
            dest=np.s_[iy0-cy0*ss:iy1-cy0*ss,ix0-cx0*ss:ix1-cx0*ss]
            np.maximum(opaque[dest],solid[sl],out=opaque[dest])
            np.maximum(rim[dest],fringe[sl],out=rim[dest])
        elif not varied_optics and core_fields and z.max() >= .46 and (x*.061 + y*.097 + seed*.172) % 1 < .23:
            # Select a minority of stronger marks without consuming layout RNG.
            # Only occupied samples near a local maximum get a substantial
            # opaque core. Neighbouring translucent coverage stays as before.
            crisp = gaussian_filter(z, .16*raster_scale, mode="constant")
            relative = crisp / np.max(crisp)
            if continuous_optics:
                # Approximate material depth from the distance to the contour
                # and the locally varying transmission of the original mark.
                # No binary white insert or threshold at the heart of a mark.
                footprint = z > z.max()*.095
                depth = distance_transform_edt(footprint)/(raster_scale+.001)
                depth = depth/(depth+.73)
                density = relative**2.20 * (.44+.56*depth)
                tau = (2.65*density).astype(np.float32)
                tau = gaussian_filter(tau,.26*raster_scale,mode="constant")
                solid = -np.expm1(-tau)
                fringe = np.zeros_like(solid)
                # Small chromatic misregistration can show on a sharp flank.
                # Limit this creative hypothesis to a stable minority and one
                # sign of the gradient in the field direction. Never fill the core.
                apply_rim = (x*.033-y*.059+seed*.092) % 1 < .43
                if apply_rim:
                    gx,gy=px-w*ss*.5,py-h*ss*.5
                    direction=np.arctan2(gy,gx)
                    fy,fx=np.gradient(crisp)
                    side=(fx*np.cos(direction)+fy*np.sin(direction))*raster_scale
                    slope=np.maximum(side-.035,0)
                    fringe=np.clip(slope*.40,0,.14)*(1-relative)**1.15*(1-solid)
            else:
                t = np.clip((relative-.62)/.38,0,1)
                solid = (.92*t*t*(3-2*t)).astype(np.float32)
                # Tiny cool shoulder, not a blue fill. Exclude high-coverage core.
                spread = gaussian_filter(z, .65*raster_scale, mode="constant")
                fringe = np.clip((spread-crisp)*2.4,0,.28)*(1-solid)
            sl=np.s_[iy0-y0:iy1-y0,ix0-x0:ix1-x0]
            dest=np.s_[iy0-cy0*ss:iy1-cy0*ss,ix0-cx0*ss:ix1-cx0*ss]
            np.maximum(opaque[dest],solid[sl],out=opaque[dest])
            np.maximum(rim[dest],fringe[sl],out=rim[dest])
    def flake(x,y,r,k):
        n=int(rng.integers(7,16)); u=np.linspace(0,np.pi*2,n,endpoint=False)+rng.uniform(-.16,.16,n)
        radii=r*(.42+.73*rng.beta(2,2,n))
        flat=rng.uniform(.34,1.1);ang=rng.uniform(0,6.283)
        scale=.50 if r>1.35 else .69
        def points(project,s,ox=0,oy=0):
            dx=np.cos(u)*radii*s;dy=np.sin(u)*radii*flat*s
            return [project(x+xx*scale,y+yy*scale) for xx,yy in zip(ox+dx*np.cos(ang)-dy*np.sin(ang),oy+dx*np.sin(ang)+dy*np.cos(ang))]
        def shape(d,project):
            d.polygon(points(project,1.0),fill=max(1,round(k*.66)))
            d.polygon(points(project,rng.uniform(.48,.82),r*rng.uniform(-.24,.24),r*rng.uniform(-.25,.18)),fill=round(k))
            if r>2 and rng.random()<.57:
                dx,dy=r*rng.uniform(-.62,.62,2)
                d.polygon(points(project,.49,dx,dy),fill=round(k*rng.uniform(.43,.81)))
                if rng.random()<.5: d.polygon(points(project,.19,-dx,-dy),fill=round(k*.40))
        stamp(x,y,r*2+2,shape)
    def fibre(x,y,L,amp):
        # Vary curvature, thickness, focus and albedo independently.
        knots=np.linspace(0,1,9); t=np.linspace(0,1,180)
        heading=np.cumsum(rng.normal(0,.61,9))
        heading[0]=rng.uniform(-.5,.5)
        theta=CubicSpline(knots,heading)(t)+rng.uniform(0,6.283)
        dx=np.cumsum(np.cos(theta))*L/len(t);dy=np.cumsum(np.sin(theta))*L/len(t)
        dx-=dx.mean();dy-=dy.mean()
        r=PchipInterpolator(knots,rng.uniform(.39,1.05,9))(t)*rng.uniform(.38,1.08)
        shade=PchipInterpolator(knots,rng.uniform(.36,1,9))(t)
        shade*=.81+.19*np.sin(t*rng.uniform(70,135)+rng.uniform(0,6.283))
        shade*=np.minimum(1,np.minimum(t/.04,(1-t)/.065))
        if rng.random()<.44:
            u=rng.uniform(.17,.79);shade*=1-.87*np.exp(-((t-u)/.015)**2)
        # Dedicated RNG so baseline positions/lengths and flakes are invariant.
        alt=np.random.default_rng(np.random.SeedSequence([seed,round(x*257)%2**32,round(y*257)%2**32]))
        # Two short bends around an unchanged long-form path, not a sine wave.
        orient=alt.choice([-1.,1.])
        for u,spread,sign in [(alt.uniform(.24,.40),alt.uniform(.03,.07),orient),
                              (alt.uniform(.57,.76),alt.uniform(.025,.06),-orient)]:
            v=np.abs((t-u)/spread)
            # Rounded hinge: localized and continuous, with its end points fixed.
            kink=np.maximum(0,1-v)**2*(1+2*np.minimum(v,1))
            bend=sign*alt.uniform(.7,2.4)*kink
            dx+=-np.sin(theta)*bend; dy+=np.cos(theta)*bend
        # Compute perpendiculars from the perturbed path, preserving proper taper.
        theta=np.arctan2(np.gradient(dy),np.gradient(dx))
        knots2=np.r_[0.,np.sort(alt.uniform(.1,.9,11)),1.]
        widths=alt.uniform(.57,1.39,len(knots2))
        r*=PchipInterpolator(knots2,widths)(t)
        shade*=PchipInterpolator(knots2,alt.uniform(.66,1.31,len(knots2)))(t)
        if alt.random()<.62:
            cut=alt.uniform(.22,.84)
            shade*=1-alt.uniform(.72,.99)*np.exp(-((t-cut)/alt.uniform(.005,.014))**4)
        # Brief wispy tip; less bright than core, at off-centre points only.
        if L>55 and alt.random()<.6:
            j=int(alt.integers(34,126)); N=int(alt.integers(8,20)); sign=alt.choice([-1.,1.])
            branch=[]
            for h in range(N):
                amp2=(h/N)**1.4*sign*alt.uniform(.24,.53)*N
                branch.append((dx[j+h]-np.sin(theta[j+h])*amp2,dy[j+h]+np.cos(theta[j+h])*amp2))
        else:
            branch=None
        # Shrink each mark about its own anchor; no density, brightness
        # or random draw changes. Width has a separate optical floor.
        length_scale=min(.12, 17./L)
        dx*=length_scale; dy*=length_scale; r*=.48
        if branch:
            branch=[(length_scale*xx,length_scale*yy) for xx,yy in branch]
        if irregular_fibre_light:
            # One continuous centreline. Sample irregular contact/occlusion
            # intervals on that line, not a row of equally spaced dots.
            # An independent seed keeps every position, contour and dust draw.
            light_rng=np.random.default_rng(np.random.SeedSequence([
                seed, int(round(x*257)) % 2**32, int(round(y*257)) % 2**32,
                0xf1b385e1]))
            count=int(light_rng.integers(2,5 if L>55 else 4))
            # Stratification prevents every bright interval piling into one end
            # without imposing a common spacing or a repeated pulse width.
            centres=(np.arange(count)+light_rng.uniform(.11,.89,count))/count
            links=np.full_like(t,.28)
            for center in centres:
                rise=light_rng.uniform(.023,.09)
                fall=light_rng.uniform(.035,.16)
                u=(t-center)/np.where(t<center,rise,fall)
                shoulder=np.clip(1-np.abs(u),0.,1.)
                links=np.maximum(links,.28+light_rng.uniform(.7,1.7)*shoulder**.72)
            if L>55:
                for center in light_rng.uniform(.20,.82,int(light_rng.integers(1,3))):
                    width=light_rng.uniform(.021,.055)
                    links*=1-light_rng.uniform(.54,.83)*np.exp(-((t-center)/width)**4)
            links=np.maximum(links,.12)
            # Hold approximate total light so the comparison is not simply
            # an increase in overall opacity.
            if np.sum(shade*links)>0:
                links*=np.clip(np.sum(shade)/np.sum(shade*links),.65,1.85)
            shade*=links

        def draw(d,project):
            if branch:
                coords=[project(x+xx,y+yy) for xx,yy in branch]
                for j in range(len(coords)-1):
                    d.line(coords[j:j+2],fill=int(amp*.35*(1-j/len(coords))),width=max(1,round(.24*raster_scale*scaling)))
            for i in range(len(t)-1):
                k=min(255,int(amp*shade[i])); n=(-np.sin(theta[i]),np.cos(theta[i]))
                j=i+1; m=(-np.sin(theta[j]),np.cos(theta[j]))
                p=[(dx[i]+n[0]*r[i],dy[i]+n[1]*r[i]),(dx[j]+m[0]*r[j],dy[j]+m[1]*r[j]),(dx[j]-m[0]*r[j],dy[j]-m[1]*r[j]),(dx[i]-n[0]*r[i],dy[i]-n[1]*r[i])]
                d.polygon([project(x+xx,y+yy) for xx,yy in p],fill=k)
        stamp(x,y,20,draw)
    for i in range(nd):
        mark_id = i
        enabled = component != "fibres" and (dust_keep is None or i in dust_keep)
        x,y=rng.uniform(0,1600),rng.uniform(0,640)
        r=np.clip(rng.lognormal(np.log(.55),.72),.20,5.)
        flake(x,y,r,rng.uniform(9,125) if r<1.35 else rng.uniform(32,215))
    for i in range(nf):
        mark_id = nd+i
        enabled = component != "particles" and (fibre_keep is None or i in fibre_keep)
        L=rng.uniform(75,189) if i<nlong else rng.uniform(11,49)
        fibre(rng.uniform(-6,1606),rng.uniform(-3,643),L,rng.uniform(56,251))
    np.clip(a,0,1,out=a)
    def reduce_field(field):
        if ss != 1:
            return field.reshape(cy1-cy0,ss,cx1-cx0,ss).mean(axis=(1,3))
        return field
    if core_fields:
        return tuple(reduce_field(field) for field in (a,opaque,rim))
    return reduce_field(a)

def composite_photo(rgb, mask, *, opaque=None, cool_rim=None, linear=False, unified_transmission=False):
    """Linear-light offline proof, with exact off/no-mark passthrough."""
    if rgb.shape[:2] != mask.shape:
        raise ValueError("photo and mask geometry differ")
    x=rgb.astype(np.float32)/255.
    lin=np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4)
    if unified_transmission and opaque is None:
        raise ValueError("unified transmission requires a transmission field")
    v=lin if unified_transmission else lin+.31*mask[...,None]*(1-lin)*(.52+.48*np.sqrt(lin))
    if opaque is not None:
        if opaque.shape != mask.shape:
            raise ValueError("core and mask geometry differ")
        # Neutral high-opacity plateau, below output white clipping.
        v=v+opaque[...,None]*np.maximum(0.,.79-v)
    if cool_rim is not None:
        if cool_rim.shape != mask.shape:
            raise ValueError("rim and mask geometry differ")
        # Approximately zero-luma axis in linear Rec.709; deliberately subtle.
        cool=np.array([-.028,-.004,.122],dtype=np.float32)
        v=np.clip(v+cool_rim[...,None]*cool,0.,1.)
    if linear:
        return v
    out=np.where(v<=.0031308,12.92*v,1.055*v**(1/2.4)-.055)
    return np.rint(np.clip(out,0,1)*255).astype(np.uint8)
