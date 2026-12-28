import json,re,sys
from tts import say; import soundfile as sf,numpy as np
from asr import asr
G=26
L={ # id: (text, speed)
'h1':('Welcome, to the Museum of Unfinished Files.',.88),'h2':('Please do not touch the exhibits.',.92),'h2b':('They have been through enough.',.88),
'h3':('Ninety-seven Percent. Artist unknown. Never completed.',.9),
'h4':('Please Keep This App Open. It has not slept since Tuesday.',.92),
'h5':('Link. Bronze. It lasted twenty minutes.',.9),
'h6':('Eight Ads and a File. The file is believed to be in the middle.',.92),
'wadr':('With all due respect...',.84),'h7':('this one is ours.',.86),'h8':("It's empty.",.84),'h9':('It finished.',.82),
'end':('Tanzeel. Built to finish.',.88),'exit':('Kindly exit through the App Store.',.9),
'a1':('Exhibit one. Ninety-seven Percent.',.9),'a2':('Artist unknown. Light, on hope.',.88),'a3':('we finish ours.',.86),'a4':('When the connection drops, Tanzeel waits. Then it carries on.',.92),
'b1':('Exhibit two. Please Keep This App Open.',.9),'b2':('A durational work. It has not slept since Tuesday.',.9),'b3':('ours is allowed to sleep.',.86),'b4':('Lock your phone. Tanzeel keeps going.',.92),
'c1':('Exhibit three. Link.',.88),'c2':('Bronze. It lasted twenty minutes.',.9),'c3':('Visitors are kindly asked to start again, from the beginning.',.92),'c4':('no.',.8),'c5':('A fresh link. The same file. Tanzeel Pro carries on.',.92),
'd1':('Exhibit four. Patience.',.86),'d2':('Sand, glass, one connection.',.88),'d3':('The museum recommends bringing lunch.',.92),'d4':('we brought sixteen.',.86),'d5':('Up to sixteen connections. One file. Tanzeel Pro.',.92),
'e1':('Exhibit five. Final, final, version three, dot zip.',.92),'e2':('Marble. To open it, kindly find a second app.',.92),'e3':('Or, one tap.',.88),
'f1':('Exhibit six. Eight Ads and a File.',.9),'f2':('Mixed media. The file is believed to be in the middle.',.92),'f3':('we only hung the file.',.88),'f4':('No ads. No account. Just your files.',.92),
'z1':('Ladies and gentlemen, the museum is now closing.',.92),'z2':('We have run out of unfinished files.',.88),'z3':('Thank you for your patience.',.9),'z4':("You won't be needing it.",.88),
't1':('On the first of January, a museum opens.',.9),'t2':('For every file that never made it.',.88),
}

only=sys.argv[1:]
try: D=json.load(open('vo/dur.json'))
except Exception: D={}
for k,(t,s) in L.items():
    if only and k not in only: continue
    x,r=say(t,G,s); e=np.abs(x); on=np.where(e>.012)[0]; x=x[max(0,on[0]-int(.02*r)):on[-1]+int(.09*r)]; x=x/np.sqrt((x[np.abs(x)>.02]**2).mean())*.12; sf.write(f'vo/{k}.wav',x,r); D[k]=round(len(x)/r,2); print(k,D[k],'|',t,'|',asr(x,r),flush=True)
json.dump(D,open('vo/dur.json','w'))
