"""Fit from virtual densities, reject unsafe sampled cell interiors, and evaluate held-out controls."""
import argparse
import json
import shutil
import tempfile
import time
from pathlib import Path

from controls import qualify, read_fixtures, twin_sample, render_fixed
import numpy as np
from scipy.ndimage import minimum_filter
from virtual_negative_reprojection import (D0, PROBE, PlaneProbe, ROMM_SRGB,
    ROMM_P3, SRGB_ROMM, XYZ_P3, recover, norm, project_chroma, sigmoid,
    jacobian, fit, DENSITY_STRESS, TRESPASS)
from virtual_scan import ENGINE, STOCKS, Y, oklab

SIDE=(27,21,21)

def neutral(n):
    grey=np.linspace(-8.81,8.69,995)
    dn=n.develop(np.repeat(grey[:,None],3,axis=1))
    m=dn.mean(axis=-1)
    keep=np.r_[True,np.diff(np.maximum.accumulate(m))>1.e-8]
    return grey[keep],dn[keep]

def query(ans,density,old):
    state,axes,ranges,tab,_=ans
    dr=state[1]; m=dr.mean(axis=-1)
    dm=density.mean(axis=-1);e=np.interp(dm,m,state[0])
    off=density-np.stack([np.interp(dm,m,x) for x in dr.T],axis=-1)
    x=(np.c_[e,off@axes.T]-ranges[:,0])*((np.asarray(SIDE)-1)/(ranges[:,1]-ranges[:,0]))
    inside=np.all((x>=0)&(x<=np.asarray(SIDE)-1),axis=-1)
    r,g,b=old.T
    hue_proxy=(g-b)/np.maximum(r-b,1.0e-10)
    gamut=b/np.maximum(r,1.e-10)
    gate=(sigmoid(r/np.maximum(g,1e-10),1.04,1.13)*sigmoid(hue_proxy,.13,.29)
          * (1.-sigmoid(hue_proxy,.78,.91))*sigmoid(gamut,.042,.09)
          *(1.-sigmoid(gamut,.59,.76)))
    cell=np.clip(x,0,np.asarray(SIDE)-1)
    lower=np.minimum(cell.astype(int),np.asarray(SIDE)-2)
    frac=cell-lower
    w=frac*frac*(3.-2*frac)
    points=np.zeros((len(old),2))
    for i in range(8):
        end=np.array([(i>>bit)&1 for bit in range(3)])
        weight=np.prod(np.where(end,w,1.-w),axis=-1)
        points+=weight[:,None]*tab[tuple((lower+end).T)]
    deltaR,deltaB=points.T
    drgb=np.stack((deltaR,-(Y[0]*deltaR+Y[2]*deltaB)/Y[1],deltaB),axis=-1)
    result=old+drgb*((old@Y)*inside*gate)[:,None]
    if np.min(result)< -1e-8:raise AssertionError('left the linear RGB octant')
    return result

def evaluation(p,model,working,space,groups=None):
    m=ROMM_SRGB.T if space=='ProPhoto RGB' else np.eye(3)
    inv=SRGB_ROMM.T if space=='ProPhoto RGB' else np.eye(3)
    d=p.plane(working)
    pre=p.plane(d,True)
    post=query(model,d,pre)
    assert np.max(np.abs((post-pre)@Y))<=1e-10
    o=render_fixed(pre);n=render_fixed(post)
    a=norm(oklab(n)-oklab(o))
    active=a>1.e-6
    outside=(working@inv).min(axis=-1)< -1.e-5
    stats=dict(n=len(active),active=int(active.sum()),outside=int(outside.sum()),
               active_outside=int((active&outside).sum()),max_final_Y=float(np.abs((n-o)@Y).max()),
               max_delta_OK=float(a.max()))
    rows=np.flatnonzero(active)
    if len(rows):
        lo=project_chroma(p,pre[rows]@m,d[rows],.25)
        hi=project_chroma(p,post[rows]@m,d[rows],.25)
        err=hi-lo
        stats.update(affected_density=[float(np.mean(z)) for z in (lo,hi)],
                     affected_worse_over_0005=int(np.sum(err>.0005)),worst_worse_density=float(err.max()))
        if groups:
            residual=np.zeros(len(active));residual[rows]=err
            stats['by_group']={name:dict(n=int(z.sum()),active=int((z&active).sum()),worse=int((z&(residual>.0005)).sum()),
                mean_delta=float(np.mean(residual[z])),max_delta=float(np.max(np.abs(residual[z]))),
                max_delta_OK=float(a[z].max()))
                for name,z in groups.items() if z.any()}
        k=rows[::max(1,len(rows)//900)]
        q=recover(p,d[k],pre[k]@m)
        real=np.log2(np.maximum(working[k],1e-12)/D0)
        stable=q.reliable.copy()
        ix=np.flatnonzero(stable)
        if ix.size:
            u,_,_=np.linalg.svd(jacobian(p,q.q[ix]),full_matrices=False)
            stress=DENSITY_STRESS*u[:,:,-1]
            q0=np.tile(q.q[ix],(2,1))
            q1=fit(p,q0,np.concatenate((d[k][ix]+stress,d[k][ix]-stress)),8)[0]
            stable[ix]&=np.maximum(*norm(q1-q0).reshape(2,-1))<=TRESPASS
        stats['recovery_sampled']=len(k)
        stats['touched_unreliable']=int(((~stable)|(norm(q.q-real)>.08)).sum())
    return stats,o,n

def geometry(n,state):
    # Prior cage discarded no scientifically relevant part of the scene;
    # this trial recomputes orientation in the product's actual working format.
    gr,bl=np.meshgrid(np.linspace(.218,.874,18),np.linspace(.133,.755,17))
    ratios=np.c_[np.ones(gr.size),gr.flatten(),(gr*bl).flatten()]
    ratios/=ratios@Y[:,None]
    ev=np.linspace(.879,4.071,19)
    src=((D0*ratios[:,None,:])*(np.exp2(ev)[None,:,None])).reshape(-1,3)@ROMM_SRGB.T
    d=n.plane(src);mu=d.mean(axis=-1)
    dn=state[1]; med=dn.mean(axis=-1)
    off=d-np.stack([np.interp(mu,med,c) for c in dn.T],axis=-1)
    axis=off.mean(axis=0);axis/=norm(axis)
    ortho=np.cross(axis,np.ones(3)/np.sqrt(3.));ortho/=norm(ortho)
    uv=np.array([axis,ortho]); uvq=off@uv.T
    return uv,np.vstack([[.67,4.28],np.c_[uvq.min(axis=0)-.026,uvq.max(axis=0)+.026]])

def make_density(state,axes,positions):
    grey, dn =state
    return np.stack([np.interp(positions[:,0],grey,c) for c in dn.T],axis=-1)+positions[:,1:]@axes

def screen_interior(n,model):
    state,axes,ranges,values,_=model
    crop=values.copy()
    step=(ranges[:,1]-ranges[:,0])/(np.array(SIDE)-1)
    root=np.stack(np.meshgrid(*map(np.arange,np.array(SIDE)-1),indexing='ij'),axis=-1).reshape(-1,3)
    neighbors=np.stack([root+np.array([(k>>i)&1 for i in range(3)]) for k in range(8)])
    potential=np.any(crop[tuple(neighbors.reshape(-1,3).T)].reshape(8,len(root),2)!=0.,axis=(0,2))
    root=root[potential]
    # Fixed, deterministic fractional locations not used for independent validation.
    fractions=np.array([[.50,.50,.50],[.19,.26,.57],[.79,.64,.39],[.31,.78,.66],
                        [.64,.24,.71],[.64,.72,.18],[.34,.28,.21]])
    pts=ranges[:,0]+(root[:,None,:]+fractions[None])*step
    d=make_density(state,axes,pts.reshape(-1,3))
    read=n.plane(d,True)
    trial=query(model,d,read)
    use=norm(trial-read)>1.e-8
    bad=np.zeros(len(d),bool)
    if np.any(use):
        lo=project_chroma(n,read[use]@ROMM_SRGB.T,d[use],.25)
        hi=project_chroma(n,trial[use]@ROMM_SRGB.T,d[use],.25)
        bad[use]=(hi-lo>.00020)
    unsafe=root[bad.reshape(len(root),len(fractions)).any(axis=1)]
    for i in range(8):
        crop[tuple((unsafe+np.asarray([(i>>j)&1 for j in range(3)])).T)]=0
    return (state,axes,ranges,crop,int(np.any(crop!=0.,axis=-1).sum())),dict(interior_probes=len(pts)*pts.shape[1],
        unsafe_cells=len(unsafe),removed_knots=int(np.any(values!=0.,axis=-1).sum()-np.any(crop!=0.,axis=-1).sum()))

def build(n):
    state=neutral(n);u,box=geometry(n,state)
    loc=np.stack(np.meshgrid(*[np.linspace(a,b,k) for (a,b),k in zip(box,SIDE)],indexing='ij'),axis=-1).reshape(-1,3)
    den=make_density(state,u,loc)
    pre=n.plane(den,True)
    alt,_,_=qualify(n,den,pre,'ProPhoto RGB')
    delta=(alt-pre)/np.maximum(pre@Y,1.e-12)[:,None]
    use=np.flatnonzero(pre@Y>.21)
    answer=recover(n,den[use],pre[use]@ROMM_SRGB.T)
    rgb=np.exp2(answer.q)@SRGB_ROMM.T
    seen=answer.reliable & (rgb.min(axis=-1)/np.maximum(rgb.max(axis=-1),1.e-10)>.05) & (answer.smin>.049) & (answer.condition<9.0)
    valid=np.zeros(len(den),dtype=np.float32);valid[use]=seen
    erode=minimum_filter(valid.reshape(SIDE),size=3,mode='constant',cval=0.)
    tab=(delta[:,[0,2]].reshape(*SIDE,2)*erode[...,None]).astype(np.float32)
    return screen_interior(n,(state,u,box,tab,int(np.any(tab!=0,axis=-1).sum())))

def holdout(p,model,fixtures):
    rng=np.random.default_rng(481194)
    g=rng.uniform(.2308,.8986,397)
    b=rng.uniform(.07012,.66613,397)
    rays=np.r_[np.c_[np.ones(len(g)),g,b][g>b],
               [[1.,.2688,.0561],[1.,.3703,.0919],[1.,.5791,.1791],[1.,.5143,.3503],[.714,.943,1.],[1.,1.,1.]]]
    rays/=rays@Y[:,None]
    ex=np.r_[np.linspace(.613,3.883,26),[.001,-2.885,4.675,5.512,6.698,8.781]]
    x=(D0*rays[:,None,:]*np.exp2(ex)[None,:,None]).reshape(-1,3)
    p3=np.array([[.97,.118,.081],[.027,.995,.059],[.152,.249,1.],[1.,.651,.072],[1,.361,.072]])
    p3/=p3@XYZ_P3[1,:,None]
    ext=(p3[:,None]*D0*np.exp2(np.linspace(-3.873,4.754,207))[None,:,None]).reshape(-1,3)
    source=np.concatenate((x@ROMM_SRGB.T,ext@ROMM_P3.T))
    masks={name:np.r_[np.repeat(np.arange(len(rays)),len(ex))==len(rays)-6+i,np.zeros(len(ext),bool)] for i,name in enumerate(('orange','tangerine','amber','skin','cool','gray'))}
    stats,_,_=evaluation(p,model,source,'ProPhoto RGB',masks)
    paired=twin_sample().copy()
    mix,orig,new=evaluation(p,model,paired.reshape(-1,3)@ROMM_SRGB.T,'ProPhoto RGB')
    def split(x):
        z=oklab(x).reshape(paired.shape)
        return norm(z[:,6,:,1:]-z[:,0,:,1:])
    mix['least_separation']=float(np.min(split(new)/np.maximum(split(orig),1.e-12)))
    frames={}
    for name,img,masks,cred in read_fixtures(fixtures):
        yy,xx=np.mgrid[:img.shape[0],:img.shape[1]]
        take=(yy%23==7)&(xx%23==9)
        for k,z in masks.items():
            if k!='input_8bit_channel_at_limit':take|=z&(yy%6==2)&(xx%6==3)
        for ev in (-1.35,0.,1.45):
            data=img[take]*np.exp2(ev)@ROMM_SRGB.T
            ans,_,_=evaluation(p,model,data,'ProPhoto RGB',{k:z[take] for k,z in masks.items()})
            frames[f'{name} {ev:+.2f}']=ans
    return dict(synthetic=stats,mixed=mix,frames=frames)

def check_holdout(stock, record, has_photos):
    synthetic=record['synthetic']
    assert synthetic['active']>0 and synthetic['recovery_sampled']>0, stock
    assert synthetic['affected_density'][1]<synthetic['affected_density'][0], stock
    assert synthetic['active_outside']==0 and synthetic['touched_unreliable']==0, stock
    assert record['mixed']['least_separation']>=.97, stock
    assert not has_photos or len(record['frames'])==6, stock
    for row in [synthetic, record['mixed'], *record['frames'].values()]:
        assert row.get('affected_worse_over_0005',0)==0, (stock,row)
    for name in ('cool','gray'):
        assert synthetic['by_group'][name]['active']==0, (stock,name)


def run():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--fixtures',type=Path,help='optional trio.jpg and lava.jpg from README');p.add_argument('--output',type=Path,required=True)
    p.add_argument('--stock',choices=STOCKS,action='append',help='repeat to limit a development run')
    a=p.parse_args();a.output.mkdir()
    report={}
    with tempfile.TemporaryDirectory(prefix='spk-warm-density-') as directory:
        res=Path(directory)/'resources'
        shutil.copytree(PROBE/'resources',res)
        shutil.copytree(ENGINE/'resources_product/profiles',res/'profiles',dirs_exist_ok=True)
        for stock in a.stock or STOCKS:
            t=time.perf_counter()
            with PlaneProbe(res,stock,'ProPhoto RGB') as probe:
                m,checked=build(probe)
                st,axis,bb,z,k=m
                np.savez_compressed(a.output/(stock+'-warm.npz'),gray=st[0],neutral=st[1],axes=axis,ranges=bb,warm=z)
                print('knots',stock,k,checked,flush=True)
                observations=holdout(probe,m,a.fixtures)
            check_holdout(stock, observations, has_photos=a.fixtures is not None)
            report[stock]=observations|dict(knots=k,interior_screen=checked,wall_s=time.perf_counter()-t)
            (a.output/'results.json').write_text(json.dumps(report,indent=2))
            print('heldout',stock,observations['synthetic'],flush=True)
if __name__=='__main__':run()
