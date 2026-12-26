"""Compose App Store screenshots (1290x2796) from raw simulator captures.
usage: shots.py <capture-raw checkout> <appstore/screenshots> [only this picture, e.g. barq]"""
import base64, pathlib, sys
from playwright.sync_api import sync_playwright

RAW = pathlib.Path(sys.argv[1])          # capture-raw checkout
OUT = pathlib.Path(sys.argv[2])          # appstore/screenshots
HERE = pathlib.Path(__file__).parent
ONLY = sys.argv[3] if len(sys.argv) > 3 else None

SLIDES = [
    # raw name, accent, (ar title, ar sub), (en title, en sub)
    # The first three show in search results: each answers "what does it do for me?".
    ("15-files", "#2dd4bf",
     ("فك ZIP بلمسة", "افتح ZIP من واتساب أو تطبيق الملفات بـ Tanzeel وبينفك فوراً بملفاتي"),
     ("Unzip files in one tap", "Open a ZIP from WhatsApp or Files with Tanzeel — it unzips into My Files")),
    ("17-player", "#fb923c",
     ("احضر وهو لسا بيوصل", "اضغط تشغيل على الفيديو، والباقي بيوصل وانت بتحضر"),
     ("Watch while it arrives", "Tap play on the video — the rest comes in while you watch")),
    ("05-browser", "#34d399",
     ("احفظ الملفات من الروابط", "اضغط رابط الملف بالمتصفح المدمج ويوصل لملفاتك"),
     ("Save files from links", "Tap a file link in the built-in browser and it lands in your files")),
    # Two phones: the one sending in front, the one it reached behind.
    (("20-barq-progress", "21-barq-done"), "#cbd5e1",
     ("من جوال لجوال<br>بدون كابل", "مع Pro: أرسل الصور والفيديو والملفات للجوال اللي جنبك، وبدون إنترنت"),
     ("Phone to phone.<br>No cable.", "With Pro: send photos, videos and files to the phone next to you, no internet needed")),
    ("04-downloads", "#38bdf8",
     ("بيكمل من وين وقف", "الملفات الكبيرة بتكمل بالخلفية، حتى لو انقطع النت"),
     ("Picks up where it stopped", "Big files keep going in the background, even if the connection drops")),
    ("14-queue", "#8b7cff",
     ("ملفاتك بالترتيب اللي بدك", "ملف ملف أو كلهم مع بعض، ومع Pro أي ملف أولاً"),
     ("Your files, your order", "One by one or all together, and with Pro any file goes first")),
    ("09-onboarding-4", "#fab333",
     ("16 طريق لنفس الملف", "مع Pro: حتى 16 اتصال للملف، وجدولة على الواي فاي"),
     ("16 lanes. One file.", "With Pro: up to 16 connections per file, plus scheduling")),
    ("07-refresh", "#38bdf8",
     ("انتهى الرابط؟ كمّل", "مع Pro: افتح الصفحة من جديد ويكمل من نفس النقطة"),
     ("Link expired? Keep going", "With Pro: reopen the page and continue from the same point")),
    ("02-onboarding-2", "#8b7cff",
     ("سكّر التطبيق، النقل بيكمل", "النسبة والسرعة والوقت المتبقي على شاشة القفل"),
     ("Close the app. It keeps going", "Progress, speed and time left on your Lock Screen")),
    ("10-onboarding-5", "#f06ab2",
     ("مرتّب ومحمي", "مع Pro: ترتيب تلقائي ومجلد خاص بـ Face ID"),
     ("Sorted & sealed", "With Pro: auto-sort and a Face ID private folder")),
]

def b64(p):
    return base64.b64encode(pathlib.Path(p).read_bytes()).decode()

FONTS = "".join(
    f"@font-face{{font-family:Plex;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'ibm-plex-sans-arabic-arabic-{w}-normal.woff2')}) format('woff2');unicode-range:U+0600-06FF,U+0750-077F,U+FB50-FDFF,U+FE70-FEFF;}}"
    for w in (400, 600, 700)) + "".join(
    f"@font-face{{font-family:Plex;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'ibm-plex-sans-arabic-latin-{w}-normal.woff2')}) format('woff2');unicode-range:U+0000-00FF,U+2000-206F;}}"
    for w in (400, 600, 700)) + "".join(
    f"@font-face{{font-family:InterX;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'inter-latin-{w}-normal.woff2')}) format('woff2');}}"
    for w in (400, 600, 800))

def page(shots, accent, title, sub, lang, index):
    shot = shots[0]
    rtl = lang == "ar"
    font = "Plex" if rtl else "InterX"
    tilt = ["-2deg", "0deg", "2deg", "-1.5deg", "1.5deg", "0deg", "-1deg", "1deg", "-2deg", "2deg"][index]
    return f"""<!doctype html><html dir="{'rtl' if rtl else 'ltr'}"><head><style>{FONTS}
*{{margin:0;box-sizing:border-box}}
body{{width:1290px;height:2796px;overflow:hidden;font-family:{font},sans-serif;color:#fff;
background:radial-gradient(120% 70% at {'85%' if rtl else '15%'} 0%, {accent}55 0%, transparent 60%),
radial-gradient(90% 60% at {'0%' if rtl else '100%'} 100%, #6d5dfc44 0%, transparent 60%),linear-gradient(170deg,#0b1424 0%,#071019 100%);}}
.glow{{position:absolute;width:900px;height:900px;border-radius:50%;filter:blur(140px);background:{accent};opacity:.22;left:195px;top:1250px}}
.top{{position:absolute;top:170px;left:96px;right:96px;text-align:center}}
.pill{{display:inline-block;padding:14px 34px;border-radius:99px;background:{accent}26;color:{accent};font-weight:600;font-size:38px;letter-spacing:{'0' if rtl else '.06em'};border:2px solid {accent}55}}
h1{{font-size:{124 if rtl else 112}px;line-height:1.12;font-weight:{700 if rtl else 800};margin-top:40px;letter-spacing:{'0' if rtl else '-.03em'}}}
p{{font-size:{52 if rtl else 48}px;line-height:1.4;color:#c4cede;margin-top:30px;font-weight:400}}
.phone{{position:absolute;left:50%;top:{900}px;width:1040px;height:2260px;margin-left:-520px;border-radius:120px;
padding:22px;background:linear-gradient(160deg,#3a4556,#11161f 40%,#2a3240);box-shadow:0 60px 140px #000a, 0 0 0 3px #ffffff22 inset;transform:rotate({tilt})}}
.phone img{{width:100%;height:100%;border-radius:100px;display:block;object-fit:cover;object-position:top}}
</style></head><body><div class="glow"></div>
<div class="top"><span class="pill">Tanzeel</span><h1>{title}</h1><p>{sub}</p></div>
{phones(shots, rtl)}</body></html>"""

def phones(shots, rtl):
    if len(shots) == 1:
        return f'<div class="phone"><img src="data:image/png;base64,{b64(shots[0])}"></div>'
    front, back = ("right", "left") if rtl else ("left", "right")
    return f"""<style>.stage{{position:absolute;left:0;top:0;width:1290px;height:2796px;overflow:hidden}}
.pair{{width:800px;height:1738px;margin:0;border-radius:96px;padding:17px;left:auto}}
.pair img{{border-radius:80px}}
.back{{{back}:-60px;top:860px;transform:rotate({'-5deg' if rtl else '5deg'})}}
.front{{{front}:-40px;top:1240px;transform:rotate({'4deg' if rtl else '-4deg'});box-shadow:0 60px 160px #000, 0 0 0 3px #ffffff33 inset}}</style>
<div class="stage"><div class="phone pair back"><img src="data:image/png;base64,{b64(shots[1])}"></div>
<div class="phone pair front"><img src="data:image/png;base64,{b64(shots[0])}"></div></div>"""

with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path="/usr/bin/google-chrome")
    pg = browser.new_page(viewport={"width": 1290, "height": 2796}, device_scale_factor=1)
    for lang in ("ar", "en"):
        (OUT / lang).mkdir(parents=True, exist_ok=True)
        if not ONLY:
            for old in (OUT / lang).glob("*.png"):
                old.unlink()
        for i, (raw, accent, ar, en) in enumerate(SLIDES):
            title, sub = ar if lang == "ar" else en
            raws = raw if isinstance(raw, tuple) else (raw,)
            name = raws[0].split("-")[1]
            if ONLY and name != ONLY:
                continue
            pg.set_content(page([RAW / "shots" / lang / f"{r}.png" for r in raws], accent, title, sub, lang, i))
            pg.wait_for_timeout(300)
            dest = OUT / lang / f"{i+1:02d}-{name if len(raws) > 1 else raws[0].split('-', 1)[1]}.png"
            pg.screenshot(path=str(dest))
            print(dest)
    browser.close()
