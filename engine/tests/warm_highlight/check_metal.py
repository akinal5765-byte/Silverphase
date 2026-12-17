"""Metal implementation acceptance, separate from the synthetic table fit."""
import argparse
from contextlib import ExitStack
import itertools,json,os,time
import tempfile
from pathlib import Path
import numpy as np
from controls import RECIPE, studio, scan, comparisons, read_fixtures
from virtual_negative_reprojection import D0,ROMM_SRGB,ROMM_P3,SRGB_ROMM,XYZ_P3,norm
from virtual_scan import ENGINE,LIB,STOCKS,STUDY,public_pair,oklab,Y

SPEC='SPK_WARM_TEST_TABLES'
APP=RECIPE|dict(input_color_space='ProPhoto RGB')
BYPASS=(
    dict(digital_scan=False),dict(digital_scan=False,extended_dynamic_range=True),
    dict(scan_film=True),dict(film_stock='fujifilm_provia_100f',scan_film=True),
    dict(scan_film=True,digital_intermediate=True,film_strength=40),
    dict(digital_intermediate=True),dict(film_strength=0),
    dict(film_stock='ilford_hp5_plus_400'),dict(film_stock='lomography_lomochrome_metropolis_fotufilm'),
    dict(dir_couplers_active=False),dict(dir_couplers_amount=.65),
    dict(density_curve_gamma=1.2),dict(camera_filter='w25')
)

def snapshot(engine,src,params):
    return scan(engine,src,params)[0]

def calibrations(b,z):
    """Ladders and exact wide/black/cold controls in the actual shader."""
    rays=np.array([[1.,.241,.057],[1.,.424,.105],[1.,.59,.187],[1.,.68,.42],
                   [.62,.9,1.2],[1.,1.,1.]])
    rays/=rays@Y[:,None]
    ev=np.linspace(-4.46,6.48,2117)
    prefix=(D0*rays[:,None,:]*np.exp2(ev)[None,:,None])@ROMM_SRGB.T
    r3=np.array([[1.,.114,.085],[1.,.375,.085],[.036,1.,.052],[.13,.31,1.]])
    assert np.any(r3@ROMM_P3.T@SRGB_ROMM.T<0)
    r3/=r3@XYZ_P3[1,:,None]
    p3=(D0*r3[:,None,:]*np.exp2(ev)[None,:,None])@ROMM_P3.T
    all_data=np.r_[prefix,p3].repeat(28,axis=0)
    marks={}
    for stock in STOCKS:
        opt=APP|dict(film_stock=stock,film_format_mm=200)
        before=snapshot(b,all_data,opt)[14::28]
        test=snapshot(z,all_data,opt)[14::28]
        np.testing.assert_array_equal(before[4:6],test[4:6],err_msg=stock+' cool and gray')
        y0=before[:6]@Y; y1=test[:6]@Y
        rev=((np.diff(y1,axis=1)<-2.e-5)&(np.diff(y0,axis=1)>=-2.e-5))
        d=oklab(test)-oklab(before)
        turn=norm(np.diff(d,axis=1))
        is_wide=(p3@SRGB_ROMM.T).min(axis=-1)<-1.e-5
        active=np.any(before[6:]!=test[6:],axis=-1)
        # One quantization word of the device's f32 -> uint16. Use a separate
        # count for real color movement to avoid overstating a floating tie.
        moves=np.max(np.abs(test[6:]-before[6:]),axis=-1)>2.0/65535
        marks[stock]=dict(added_luma_reversals=int(rev.sum()),max_delta_y=float(np.max(np.abs(y1-y0))),
                          max_local_delta_ok=float(turn.max()),outwide_N=int(is_wide.sum()),
                          outwide_any_change=int((active&is_wide).sum()),
                          outwide_material_change=int((moves&is_wide).sum()))
        assert not rev.any() and not (active&is_wide).any(), marks[stock]
        assert marks[stock]['max_delta_y'] < .004, marks[stock]
        print('native warm ramps',stock,marks[stock],flush=True)
    return marks

def clock(b,z,origin='mixed'):
    W,H=2560,1706
    src=studio(W,H)[0]
    if origin=='warm pressure':
        yy,xx=np.mgrid[:H,:W]
        rays=np.array([1.,.38,.089]);rays/=rays@Y
        src=(D0*np.exp2(1.28+1.29*xx/(W-1)+.11*np.sin(yy/47)))[...,None]*rays
    src=(src@ROMM_SRGB.T).astype(np.float32)
    opt=APP|dict(film_stock='kodak_portra_400')
    latency=[[],[]]
    with b.open(src,opt) as b0, z.open(src,opt) as z0:
        b0.render('full');z0.render('full')
        for i in range(36):
            k=int(i%4 in (1,2))
            s=(b0,z0)[k]; t=time.perf_counter()
            s.set_params(dict(scan_exposure_ev=.031*(i-17)))
            _,r=s.render('full',reprint=True)
            ms=(time.perf_counter()-t)*1000
            assert r.negative_was_cached
            if i>=4:latency[k].append([ms,r.elapsed_ms])
    return {n:dict(n=len(v),p50=np.median(v,axis=0).tolist(),p90=np.percentile(v,90,axis=0).tolist())
            for n,v in zip(('#108','#108 plus local warm prototype'),latency)}

def route_contract(base, new, ordinary, root):
    # A small full-size tier exercise, with enough samples in the validated
    # ProPhoto gate to ensure the test does not pass by never applying it.
    src = studio(364, 246)[0]
    pro = (src@ROMM_SRGB.T).astype(np.float32)
    recipe = APP|dict(film_stock='kodak_portra_400', preview_long_edge=800)
    guards = [dict(input_color_space='sRGB'), dict(density_curve_gamma=1.07),
              dict(film_stock='ilford_hp5_plus_400'), dict(scan_film=True),
              dict(digital_intermediate=True)]
    check = {}
    for flags in guards:
        options = recipe|flags
        image = src if options['input_color_space']=='sRGB' else pro
        np.testing.assert_array_equal(snapshot(new,image,options),snapshot(base,image,options),
                                      err_msg=str(flags))
    check['additional_bypass_exact']=len(guards)
    result = []
    for tier in ('live','preview','full'):
        with base.open(pro, recipe) as old, new.open(pro, recipe) as trial:
            b=old.render(tier)[0]
            t=trial.render(tier)[0]
            assert b.shape==t.shape
            assert np.any(b!=t), (tier,'study branch must be exercised')
            assert np.array_equal(b[...,3], t[...,3]), (tier,'alpha')
            if tier=='live':
                for knob,value in (('scan_exposure_ev', .8),('scan_warmth',30.),
                                   ('scan_tint',-30.),('scan_contrast',30.),('scan_softness',30.)):
                    trial.set_params({knob:value})
                    opt=trial.render(tier,reprint=True)
                    assert opt[1].negative_was_cached and np.any(opt[0]!=t), knob
                    trial.set_params({knob:0})
                    np.testing.assert_array_equal(trial.render(tier,reprint=True)[0],t,err_msg=knob)
            with (base.open(pro, recipe|dict(striped=True,strip_rows=43)) as o,
                  new.open(pro, recipe|dict(striped=True,strip_rows=43)) as n):
                np.testing.assert_array_equal(o.render(tier)[0],b,err_msg=tier+' #108 stripes')
                np.testing.assert_array_equal(n.render(tier)[0],t,err_msg=tier+' trial stripes')
            result.append(dict(tier=tier,shape=list(t.shape),changed_pixels=int(np.any(b!=t,axis=-1).sum())))
    check['tiers']=result
    check['cached_controls_restored_exact']=5
    with (base.open(pro, recipe|dict(grain_active=True,halation_active=True)) as previous,
          new.open(pro, recipe|dict(grain_active=True,halation_active=True)) as trial):
        b=previous.render('full')[0]
        t=trial.render('full')[0]
        repeat=trial.render('full',reprint=True)
        np.testing.assert_array_equal(t,repeat[0],err_msg='grain/halation stable with same recipe')
        assert np.any(b!=t) and repeat[1].negative_was_cached
        np.testing.assert_array_equal(t[...,3],b[...,3])
    check['grain_halation_reprint_exact']=True
    if ordinary:
        with (public_pair(ordinary/LIB,ordinary/'resources',root/'main-sealed') as pinned,
              public_pair(ENGINE/'build'/LIB,ENGINE/'resources',root/'main-working') as shipping):
            metal='spektrafilm.metallib'
            assert (ordinary/'resources'/metal).read_bytes()==(ENGINE/'resources'/metal).read_bytes()
            for flags in ({},dict(digital_scan=False),dict(scan_film=True)):
                options=recipe|flags
                # Test with the prototype environment set: ordinary code must still not load it.
                np.testing.assert_array_equal(snapshot(pinned,pro,options),snapshot(shipping,pro,options))
        check['ordinary_metal_byte_exact']=True
        check['ordinary_paths_pixel_exact']=3
    print('guarded prototype contract',check,flush=True)
    return check


def run():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--fixtures',type=Path,help='optional trio.jpg and lava.jpg from README')
    p.add_argument('--tables',type=Path,required=True,help='export_tables.py output')
    p.add_argument('--ordinary',type=Path,help='sealed main dylib and resources; optional byte parity checkpoint')
    p.add_argument('--sanity-only',action='store_true',help='compare paired kernels on a few short tests only')
    p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();a.output.mkdir()
    for film in STOCKS:
        if not (a.tables/f'{film}.warm').is_file():
            p.error(f'missing checked payload for {film}')
    os.environ[SPEC]=str(a.tables.resolve())
    variants=ENGINE/'build/virtual-warm-highlight-test'
    switches=0;disabled=0
    frame_reports={};subtle=[]
    with ExitStack() as st:
        root=Path(st.enter_context(tempfile.TemporaryDirectory(prefix='spk-warm-metal-')))
        base=st.enter_context(public_pair(STUDY/LIB,STUDY/'resources',root/'baseline'))
        new=st.enter_context(public_pair(variants/LIB,variants/'resources',root/'native-warm-study'))
        checks = route_contract(base, new, a.ordinary, root)
        if a.sanity_only:
            (a.output/'results.json').write_text(json.dumps(checks,indent=2))
            return
        for scene,src,region,credit in read_fixtures(a.fixtures):
            for flags in BYPASS:
                recipe=APP|dict(film_stock='kodak_portra_400')|flags
                np.testing.assert_array_equal(snapshot(base,src@ROMM_SRGB.T,recipe),
                                              snapshot(new,src@ROMM_SRGB.T,recipe),err_msg=str(flags))
                switches+=1
            marks=[]
            for ev in (-1.35,0.,1.45):
                data=src*np.exp2(ev); rgb=data@ROMM_SRGB.T
                cols=[]
                floor=(src@Y>.04)&(norm(oklab(src)[...,1:])>.028)
                for stock in STOCKS:
                    opt=APP|dict(film_stock=stock)
                    before=snapshot(base,rgb,opt); test=snapshot(new,rgb,opt)
                    name=os.environ.pop(SPEC)
                    try: bypass=snapshot(new,rgb,opt)
                    finally:os.environ[SPEC]=name
                    np.testing.assert_array_equal(before,bypass,err_msg=f'{scene}, {ev}, {stock}, disabled')
                    disabled+=1
                    marks.append(dict(ev=ev,stock=stock,meaningful=int((np.max(abs(test-before),axis=-1)>2/65535).sum()),
                                      room_pixels=int(np.prod(floor.shape)),max_linear_Y=float(np.max(np.abs((test-before)@Y)))))
                    cols.append((stock,oklab(before[floor])[:,1:],oklab(test[floor])[:,1:]))
                    if (stock=='kodak_portra_400' and ev in (0.,1.45)) or (ev==0 and stock=='kodak_ektar_100'):
                        comparisons(data,[('#108',before),('Warm-region trial',test)],a.output,scene,f'{stock}-{ev:+.2f}EV',credit)
                for x,y in itertools.combinations(cols,2):
                    d0=norm(x[1]-y[1]).mean();d1=norm(x[2]-y[2]).mean()
                    subtle.append(dict(scene=scene,ev=ev,films=[x[0],y[0]],sep_base=float(d0),sep_trial=float(d1),
                                       retention=float(d1/max(d0,1e-11))))
            frame_reports[scene]=marks
            print('Metal frames completed',scene,len(marks),'routes still exact',switches,flush=True)
        ramps=calibrations(base,new)
        pace={'mixed':clock(base,new,'mixed'),'warm_pressure':clock(base,new,'warm pressure')}
        print('Metal reprint timing',pace,flush=True)
        quality=sorted(subtle,key=lambda q:q['retention'])
        assert not a.fixtures or len(subtle)==60, len(subtle)
        assert not quality or quality[0]['retention']>=.95, quality[0]
        result=dict(route_contract=checks,frames=frame_reports,preparation_guard_exact=switches,disabled_route_pairs_exact=disabled,
                    stocks_separation=quality,native_warm_gradient=ramps,cached_2560x1706=pace)
        (a.output/'results.json').write_text(json.dumps(result,indent=2))
        print('Least stock retention',quality[0] if quality else None,flush=True)
if __name__=='__main__':run()
