import asyncio,sys,json,cv2,numpy as np
from playwright.sync_api import sync_playwright
class UI:
    def __init__(s,scale=2):
        s.p=sync_playwright().start(); s.b=s.p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--no-sandbox','--disable-gpu','--font-render-hinting=none']); s.pg=s.b.new_page(viewport=dict(width=402,height=865),device_scale_factor=scale); s.pg.goto('file:///home/claude/work/ui/ui.html'); s.pg.evaluate('document.fonts.ready'); s.c={}
    def shot(s,f,st):
        k=f+json.dumps(st,sort_keys=True)
        if k not in s.c:
            if len(s.c)>60: s.c.clear()
            s.pg.evaluate('([f,s])=>draw(f,s)',[f,st]); s.c[k]=cv2.imdecode(np.frombuffer(s.pg.screenshot(type='png'),np.uint8),1)[:,:,::-1].copy()
        return s.c[k]
    def close(s): s.b.close(); s.p.stop()
