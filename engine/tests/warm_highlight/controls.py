"""Negative-only qualification and independent, non-physical visual controls."""
import hashlib
import io
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageCms, ImageDraw, ImageFont, ImageOps

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from virtual_negative_reprojection import (D0, ROMM_SRGB, SRGB_ROMM, recover,
    norm, sigmoid, project_chroma, jacobian, fit, DENSITY_STRESS, TRESPASS)
from virtual_scan import OPTIONS, oklab, Y

RD = np.float32

M=np.array([[.41222147,.53633254,.05144599],
            [.21190350,.68069955,.10739696],
            [.08830246,.28171884,.62997870]])

MI=np.array([[4.07674166,-3.30771159,.23096993],
             [-1.268438,2.60975740,-.34131940],
             [-.00419609,-.70341861,1.70761470]])

def hue(x):
    o=oklab(np.maximum(x,0.))
    return np.degrees(np.arctan2(o[...,2],o[...,1])),norm(o[...,1:])

def wrap(deg):return (deg+180)%360-180

def render_fixed(pre):
    """Default #108 shoulder emulator for measurement, not the shader under test."""
    active_y=np.maximum(pre@Y,1.0e-10)
    maxrgb=pre.max(axis=-1); minrgb=pre.min(axis=-1)
    chroma=(maxrgb-minrgb)/np.maximum(maxrgb,1e-10)
    vivid=sigmoid(chroma,.24,.95)
    ss=pre**2
    soft=(ss*pre).sum(axis=-1)/np.maximum(ss.sum(axis=-1),1e-20)
    anchor=.65*active_y+.35*np.maximum(soft,active_y)
    exposed=.18*(anchor/.18)**1.
    knee=.42
    room=1.-knee
    val=exposed.copy()
    ix=val>knee
    val[ix]=1.-room/np.sqrt(1.+2*(val[ix]-knee)/room)
    roll=val/np.maximum(exposed,1e-12)
    fade=roll+(1.-roll)*.92*vivid
    val *= active_y/anchor + (1.-active_y/anchor)*(1.-roll)*(1.-.61*vivid)
    shoulder_bound=fade*np.maximum((active_y-minrgb)/active_y,
                               ((maxrgb-active_y)/active_y)*val/np.maximum(1.-val,1e-6))
    sat=fade.copy()
    ix=shoulder_bound>.8
    t=shoulder_bound[ix]-.8
    sat[ix] *= (.8+.2*t/(.2+t))/shoulder_bound[ix]
    C=pre/active_y[:,None]
    lms=np.maximum(C@M.T,0)
    r=1.+sat[:,None]*(np.sqrt(lms)-1.)
    v=r**2@MI.T
    initial=v/np.maximum(v@Y,1e-10)[:,None]-1
    def gamut_limit(d):
        return np.maximum(-d.min(axis=-1),d.max(axis=-1)*val/np.maximum(1.-val,1.0e-6))
    limit=gamut_limit(initial); t=np.maximum(limit-.9,0)
    initial*=np.where(limit>.9,(.9+.1*t/(.1+t))/np.maximum(limit,1e-10),1.)[:,None]
    baseline=val[:,None]*(1+initial)
    bypass=(sat>=1.)|(active_y<=1e-9)
    baseline[bypass]=val[bypass,None]*(1+(C[bypass]-1)*sat[bypass,None])
    return baseline

def ok_to_rgb(z):
    lms= (z@np.array([[1,1,1],[.3963377774,-.1055613458,-.0894841775],
                             [.2158037573,-.0638541728,-1.2914855480]]))**3
    return lms @ np.array([[4.0767416621,-1.2684380046,-.0041960863],
                           [-3.3077115913,2.6097574011,-.7034186147],
                           [.2309699292,-.3413193965,1.7076147010]])

def rotate(col, degrees):
    lab=oklab(col); th=np.radians(degrees)
    a,b=lab[:,1:].T; u,v=np.cos(th),np.sin(th)
    c=ok_to_rgb(np.c_[lab[:,0],a*u-b*v,a*v+b*u])
    c*=((col@Y)/np.maximum(c@Y,1.0e-12))[:,None]
    return c

RECIPE = OPTIONS | dict(output_cctf_encoding=False, film_format_mm=36,
                        film_match_ev=0, scanner_sharpening_amount=0)

def studio(w=672, h=448):
    x, y = np.meshgrid((np.arange(w)+.5)/w, (np.arange(h)+.5)/h)
    def bloom(cx, cy, sx, sy):
        return np.exp(-.5*(((x-cx)/sx)**2 + ((y-cy)/sy)**2))
    def color(v, c):
        return np.asarray(v)[...,None] * np.asarray(c)
    def disk(cx,cy,sx,sy):
        return np.maximum(1-((x-cx)/sx)**2-((y-cy)/sy)**2,0.)
    def mix(a,b,t):
        return a*(1-t[...,None])+b*t[...,None]
    scene = color(.017+.067*y+.006*np.cos(2*np.pi*x*7)**2,[.61,.72,.94])
    neutral_m = (x>.12)&(x<.88)&(y>.72)&(y<.78)
    neutral = .184*np.exp2(6*(x-.5))
    scene = mix(scene,np.repeat(neutral[...,None],3,axis=-1),neutral_m)
    left = disk(.33,.45,.22,.27)
    right = disk(.66,.45,.22,.27)
    for i, weight in enumerate((left,right)):
        warm = bloom(.20+i*.30,.28,.14,.22)
        cool = bloom(.43+i*.29,.42,.14,.25)
        illum = color(.15+1.12*warm,[1.08,.73,.52])+color(.28+1.10*cool,[.60,.83,1.39])
        shade = (.06+.6*np.sqrt(weight))*(1+.042*np.cos(197*x+13*y)*np.sin(182*y))
        reflect = np.array([.73,.38,.24] if i==0 else [.70,.75,.81])
        scene = mix(scene,color(shade,reflect)*illum,np.minimum(1.,30*weight))
    top = ((x>.18)&(x<.82)&(y>.09)&(y<.16))
    signs = [([1.,.22,.038],.086), ([1.,.44,.083],.125), ([1.,.72,.19],.15)]
    orange_y = .184*np.exp2((x-.26)*10)
    for c,y0 in signs:
        scene = mix(scene,color(orange_y,c),top & (np.abs(y-y0)<.009))
    scene += (color(4.6*bloom(.704,.118,.041,.030), [1.,.28,.042])
              +color(.3*bloom(.76,.43,.025,.027),[.55,.79,1.22]))
    # Avoid combining the intentional lights with the exact neutral controls.
    scene = np.where(neutral_m[...,None],np.repeat(neutral[...,None],3,axis=-1),scene)
    return np.clip(scene,1e-5,None).astype(RD), {'neutral':neutral_m, 'warm_emitters':top, 'skin_proxy':left>.40, 'mixed_light':right>.35}

def transfer(x):
    x = np.maximum(np.asarray(x), 0.)
    return np.where(x <= .0031308, 12.92*x, 1.055*x**(1/2.4)-.055)

def decode(x):
    x = np.asarray(x)
    return np.where(x <= .04045, x/12.92, ((x+.055)/1.055)**2.4)

def picture(data):
    return Image.fromarray(np.rint(255*np.clip(transfer(data),0,1)).astype('uint8'))

def comparisons(source, funds, folder, name, tag, attribution):
    # Same display transform, no view-side curves or differential resizing.
    boxes=[picture(source)]+[picture(v) for _,v in funds]
    width,height=boxes[0].size
    labels=['Input (display clip only)']+[k for k,_ in funds]
    font=ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc',17)
    spacing=9
    out=Image.new('RGB',(spacing+len(boxes)*(width+spacing),height+86),'#252629')
    draw=ImageDraw.Draw(out)
    draw.text((spacing,5),name+'   |   '+tag,fill='#ffffff',font=font)
    for i,(box,label) in enumerate(zip(boxes,labels)):
        x=spacing+(width+spacing)*i
        draw.text((x,32),label,fill='#eeeeee',font=font)
        out.paste(box,(x,58))
    draw.text((spacing,height+63),attribution.split(';')[0],fill='#cccccc',font=font)
    out.save(folder/(tag+'-'+name+'.jpg'), quality=94,subsampling=0)

def scan(engine, src, recipe):
    with engine.open(src,recipe) as session:
        arr,r=session.render('full')
    return arr[:,:,:3].astype(RD)/65535, r.elapsed_ms

def read_fixtures(root):
    fingerprints = {
        'trio': 'f0c5baad7a93e6a6ee483c83cf79aac061d3734323c28788d47bacdb3a484c55',
        'lava': 'd463f559a6687ed38893054279956ac5429d2f9a68178ce06188bcb1925318c4',
    }
    if root is None:
        return
    for name, bounds, credit in [
        ('trio',{'left_skin':[(.182,.365,.215,.433)],
                 'center_skin':[(.46,.448,.495,.508),(.525,.447,.551,.507)],
                 'right_skin':[(.686,.49,.719,.535)],
                 'cool_window':[(.41,.45,.435,.53),(.585,.484,.611,.561)]},
         'NASA / ISS Expedition 67, iss067e379039'),
        ('lava',{'orange_lava':[(.137,.715,.76,.836)], 'warm_smoke':[(.222,.580,.424,.720)]},
         'USGS / M. Patrick, Hawaiʻi Volcano Observatory')]:
        path=root/(name+'.jpg')
        fingerprint=hashlib.sha256(path.read_bytes()).hexdigest()
        if fingerprint!=fingerprints[name]:
            raise ValueError(f'Unexpected fixture SHA-256 for {path.name}: {fingerprint}')
        with Image.open(path) as img:
            ex=ImageOps.exif_transpose(img)
            prof=ex.info.get('icc_profile')
            ex=(ImageCms.profileToProfile(ex,ImageCms.ImageCmsProfile(io.BytesIO(prof)),ImageCms.createProfile('sRGB'),outputMode='RGB')
                if prof else ex.convert('RGB'))
            ex.thumbnail((1280,853),Image.Resampling.LANCZOS)
            encoded=np.float32(np.asarray(ex)/255.)
        srgb=decode(encoded).astype(np.float32)
        yy,xx=np.mgrid[:srgb.shape[0],:srgb.shape[1]]
        xx=(xx+.5)/srgb.shape[1];yy=(yy+.5)/srgb.shape[0]
        h, C=hue(srgb); lum=srgb@Y
        masks={}
        for k,bb in bounds.items():
            def box(q):
                x1,y1,x2,y2=q
                return (xx>=x1)&(xx<x2)&(yy>=y1)&(yy<y2)
            m=np.logical_or.reduce([box(q) for q in bb])
            if name=='lava':m &= (h>=22)&(h<=92)&(C>.042)&(lum>.07)
            masks[k]=m
        masks['input_8bit_channel_at_limit']=(encoded>=1.0).any(axis=-1)
        yield name,srgb,masks,credit+' SHA-256 '+fingerprint

def twin_sample():
    # Independent controls: the same synthetic surface under different mixes of
    # warm and cool light, balanced to *measurably equal luminance*, not neutralized.
    s=np.array([[.97,.71,.51],[.84,.56,.39],[.68,.43,.26],[.60,.33,.19],[1.,1.,1.]])
    sourceY=np.array([.207,.346,.514,.691,1.05])
    warm=np.array([1.22,.87,.59]); cool=np.array([.66,.90,1.32])
    ks=np.array([.06,.16,.31,.47,.65,.80,.96])
    light=warm[None,:]*ks[:,None]+cool[None,:]*(1.-ks[:,None])
    v=(s[:,None,:]*light[None,:,:])
    v/=((v@Y)[...,None])
    rhs=v[:,:,None,:]*sourceY[None,None,:,None]
    return rhs

def qualify(probe,d,pre,space):
    if space=='ProPhoto RGB':to_work=ROMM_SRGB.T;to_srgb=SRGB_ROMM.T
    else:to_work=np.eye(3);to_srgb=np.eye(3)
    # Early photometric screen. No ground-truth or source RGB enters the
    # candidate. Perceived hue of a strongly saturated light is not a
    # legitimate stand-in for unstable virtual negative coordinates.
    r,g,b=pre.T
    hh=(g-b)/np.maximum(r-b,1e-10)
    front=(r>g)&(g>b)&(hh>.10)&(hh<.9)&(pre@Y>.21)
    ix=np.flatnonzero(front)
    updated=pre.copy()
    provenance=dict(total=len(pre),audited=len(ix),accepted=0,ambiguous=0,gamut_excluded=0)
    if not len(ix):return updated,provenance,{}
    den=d[ix]; start=pre[ix]
    q=recover(probe,den,start@to_work)
    good=q.reliable
    if good.any():
        u,_,_=np.linalg.svd(jacobian(probe,q.q[good]),full_matrices=False)
        shift=DENSITY_STRESS*u[:,:,-1]
        begins=np.tile(q.q[good],(2,1))
        target=np.concatenate((den[good]+shift,den[good]-shift))
        projected=fit(probe,begins,target,8)[0]
        good[good]&=np.maximum(*norm(projected-begins).reshape(2,-1))<=TRESPASS
    provenance['ambiguous']=int((~good).sum())
    linear=D0*np.exp2(q.q)@to_srgb
    mx=linear.max(axis=-1); mn=linear.min(axis=-1)
    gamut=mn/np.maximum(mx,1e-10)
    provenance['gamut_excluded']=int((gamut<.026).sum())
    luminosity=np.maximum(linear@Y,1e-12)
    ev=np.log2(luminosity/D0)
    weight=(good * sigmoid(gamut,.026,.091) * sigmoid(q.smin,.045,.105)
       * sigmoid(ev,.82,1.31)*(1.-sigmoid(ev,3.11,4.11)))
    a=np.flatnonzero(weight>0)
    if not len(a):return updated,provenance,{}
    # Time-locked target from this exact stock at neutral 0 EV, *not* the
    # recovered RGB itself and not a scene white. Hold ratios and shift
    # exposure of the inverse of the virtual model.
    anchored=(D0*linear[a]/luminosity[a,None])@to_work
    end=probe.plane(probe.plane(anchored),True)
    ha,_=hue(end); hs,cs=hue(start[a])
    d_angle=wrap(ha-hs)
    delta=(d_angle*.65/np.sqrt(1.+(d_angle/4.5)**2))*weight[a]*sigmoid(cs,.026,.065)
    proposed=rotate(start[a],delta)
    val=(proposed.min(axis=-1)/np.maximum(proposed.max(axis=-1),1.e-10))
    delta*=sigmoid(val,.018,.047)
    low=project_chroma(probe,start[a]@to_work,den[a],.25)
    high=project_chroma(probe,rotate(start[a],delta)@to_work,den[a],.25)
    delta*=sigmoid(low-high,.00018,.0016)
    alt=rotate(start[a],delta)
    hi=project_chroma(probe,alt@to_work,den[a],.25)
    apply=(np.abs(delta)>1e-6)&(hi<=low)
    provenance['accepted']=int(apply.sum())
    if apply.any():updated[ix[a[apply]]]=alt[apply]
    exact=dict(indices=ix[a[apply]],rho0=low[apply],rho1=hi[apply],angles=delta[apply])
    return updated,provenance,exact
