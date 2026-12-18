# Prototype: find the delay of an SRT by correlating cue spans with detected speech spans (0.1 s grid), pure Python bitsets.
import random, time
random.seed(1); STEP=0.1
def bits(spans,length):
    v=0
    for a,b in spans:
        i,j=max(0,int(a/STEP)),min(length,int(b/STEP)+1)
        if j>i: v|=((1<<(j-i))-1)<<i
    return v
def scenario(true,miss,dur=900):
    t=0;cues=[]
    while t<dur:
        t+=random.uniform(1,9);d=random.uniform(1,4.5);cues.append((t,t+d));t+=d
    sp=[(a-true+random.gauss(0,.15),b-true+random.gauss(0,.2)) for a,b in cues if random.random()>miss]
    for _ in range(int(dur*.015)):   # speech with no subtitle (music, untranslated, grunts) and VAD false positives
        a=random.uniform(0,dur);sp.append((a,a+random.uniform(.5,3)))
    return cues,sp
def detect(cues,sp,w0,W,maxoff=120):
    n=int(W/STEP); L=int(maxoff/STEP); T=int((w0+W+maxoff+10)/STEP)
    sub=bits(cues,T+L); speech=bits([(max(a,w0),min(b,w0+W)) for a,b in sp if b>w0 and a<w0+W],T)
    spw=(speech>>int(w0/STEP))&((1<<n)-1)
    dsp=bin(spw).count('1')/n; scores=[]
    for k in range(-L,L+1):   # subtitle at file time t is speech at t-k
        s=(sub>>(int(w0/STEP)+k))&((1<<n)-1)
        ov=bin(spw&s).count('1'); dsub=bin(s).count('1')/n
        scores.append(ov-n*dsp*dsub)
    i=max(range(len(scores)),key=scores.__getitem__)
    m=sum(scores)/len(scores);sd=(sum((x-m)**2 for x in scores)/len(scores))**.5
    return (i-L)*STEP,(scores[i]-m)/(sd+1e-9)
for miss in (0.1,0.4):
  for W in (20,45,90,180):
    ok=0;N=60;t0=time.time();good=[];bad=[]
    for _ in range(N):
        true=random.uniform(-60,60);cues,sp=scenario(true,miss)
        off,conf=detect(cues,sp,random.uniform(130,500),W)
        (good if abs(off-true)<=0.4 else bad).append(conf)
    ms=(time.time()-t0)/N*1000
    thr=8
    acc=len(good)/N
    print(f"missed-cues {miss:.0%} window {W:3d}s: correct {acc:4.0%}  min conf correct {min(good):5.1f}  max conf wrong {max(bad) if bad else 0:5.1f}  {ms:.0f} ms/py-run")
