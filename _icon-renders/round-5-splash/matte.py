import sys; from PIL import Image; import numpy as np
out=sys.argv[1]
def matte(r,N):
    B=np.array(Image.open(f't3/black-{r}-{N}.png').convert('RGBA')).astype(float)
    W=np.array(Image.open(f't3/white-{r}-{N}.png').convert('RGBA')).astype(float)
    a=np.clip(1-(W[...,:3]-B[...,:3]).mean(-1)/255,0,1)
    k=N/1024; yy,xx=np.mgrid[0:N,0:N]; d=np.hypot(xx+.5-512*k,yy+.5-532*k)
    a[d>391*k]=0; a[B[...,3]<255]=0; a[a<2/255]=0
    c=np.where(a[...,None]>0,np.clip(B[...,:3]/np.maximum(a[...,None],1e-6),0,255),0)
    return Image.fromarray(np.dstack([c,a*255]).round().astype(np.uint8),'RGBA')
def bbox(im,t=0):
    a=np.array(im)[...,3]; ys,xs=np.where(a>t); return (xs.min(),ys.min(),xs.max()+1,ys.max()+1)
for r,name in [('Default','light'),('Dark','dark')]:
    m=matte(r,1024); m.save(f'{out}/{name}-1024.png')
    print(name,'bbox a>0',bbox(m),'a>=128',bbox(m,127))
    big=matte(r,2520).convert('RGBa')
    for s,px in [(1,420),(2,840),(3,1260)]:
        big.resize((px,px),Image.LANCZOS).convert('RGBA').save(f'{out}/{name}@{s}x.png')
old=Image.open('wt/iOS/Design/Splash/icon-1-approved.png').convert('RGBA')
print('old size',old.size,'bbox a>0',bbox(old),'a>=128',bbox(old,127))
bgs={'lavender':(0xE9,0xDD,0xF5),'plum':(0x1A,0x10,0x20)}
imgs={'light':Image.open(f'{out}/light-1024.png'),'dark':Image.open(f'{out}/dark-1024.png'),'old':old.resize((1024,1024),Image.LANCZOS) if old.size!=(1024,1024) else old}
sheet=Image.new('RGB',(3*520+10,2*520+10),'white')
for j,(bn,col) in enumerate(bgs.items()):
    for i,(n,im) in enumerate([('old',imgs['old']),('light',imgs['light']),('dark',imgs['dark'])]):
        c=Image.new('RGBA',(1024,1024),col+(255,)); c.alpha_composite(im); c.convert('RGB').save(f'{out}/preview-{n}-on-{bn}.png')
        sheet.paste(c.convert('RGB').resize((510,510),Image.LANCZOS),(10+i*520,10+j*520))
sheet.save(f'{out}/preview-sheet.png')
