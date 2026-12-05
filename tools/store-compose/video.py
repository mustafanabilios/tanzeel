"""Edit the App Preview (886x1920, 30 fps, H.264 + AAC) from raw simulator clips."""
import base64, math, pathlib, subprocess, sys, wave
import numpy as np
from playwright.sync_api import sync_playwright

RAW = pathlib.Path(sys.argv[1])
OUT = pathlib.Path(sys.argv[2])
ICON = pathlib.Path(sys.argv[3])
HERE = pathlib.Path(__file__).parent
TMP = HERE / "vtmp"
TMP.mkdir(exist_ok=True)
W, H, FPS = 886, 1920, 30

TEXT = {
    "en": {"b": ("More connections.", "More speed."), "c": ("Browse. Tap.", "Saved to Files."),
           "end1": "Tanzeel Files", "end2": "Your files, at full speed."},
    "ar": {"b": ("اتصالات أكثر،", "سرعة أكبر."), "c": ("تصفّح واضغط،", "وانحفظ بملفاتك."),
           "end1": "Tanzeel للملفات", "end2": "ملفاتك بأقصى سرعة."},
}
# (clip, start, duration, speed) — start found per language from the footage itself
CUTS = {}

def brightness(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vf", "fps=4,scale=20:44,format=gray",
                          "-f", "rawvideo", "-"], capture_output=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, 880).mean(1)

def app_start(path, level=10):
    """Seconds at which the app's first frame appears (after home screen + black launch)."""
    b = brightness(path)
    i = 0
    while i < len(b) and b[i] > level: i += 1      # home screen
    while i < len(b) and b[i] <= level: i += 1     # launch
    return i / 4, b

def plan(lang):
    v = RAW / "video" / lang
    t, _ = app_start(v / "film-onboarding.mov")
    CUTS["a"] = ("film-onboarding", t + 0.4, 9.6, 1.35)
    t, _ = app_start(v / "film-downloads.mov")
    CUTS["b"] = ("film-downloads", t + 0.9, 9.0, 1.25)
    t, b = app_start(v / "film-browser.mov")
    k = int(t * 4)
    flashes = [i for i in range(k, len(b)) if b[i] < 5 or b[i] > 100]   # black / white page-load frames
    k = (flashes[-1] + 1) if flashes else k
    CUTS["c"] = ("film-browser", k / 4 + 0.1, 6.0, 1.0)
    print(lang, CUTS)

def b64(p): return base64.b64encode(pathlib.Path(p).read_bytes()).decode()

FONTS = "".join(
    f"@font-face{{font-family:Plex;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'ibm-plex-sans-arabic-arabic-{w}-normal.woff2')});unicode-range:U+0600-06FF,U+FB50-FDFF,U+FE70-FEFF;}}"
    for w in (600, 700)) + "".join(
    f"@font-face{{font-family:Plex;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'ibm-plex-sans-arabic-latin-{w}-normal.woff2')});unicode-range:U+0000-00FF,U+2000-206F;}}"
    for w in (600, 700)) + "".join(
    f"@font-face{{font-family:InterX;font-weight:{w};src:url(data:font/woff2;base64,{b64(HERE/f'inter-latin-{w}-normal.woff2')});}}"
    for w in (600, 800))

def render(pg, html, path, w, h, transparent=True):
    pg.set_viewport_size({"width": w, "height": h})
    pg.set_content(html)
    pg.wait_for_timeout(250)
    pg.screenshot(path=str(path), omit_background=transparent)

def base_css(lang):
    rtl = lang == "ar"
    return f"""{FONTS}*{{margin:0;box-sizing:border-box}}html,body{{background:transparent}}
body{{font-family:{'Plex' if rtl else 'InterX'},sans-serif;color:#fff;direction:{'rtl' if rtl else 'ltr'}}}"""

def assets(lang):
    rtl = lang == "ar"
    t = TEXT[lang]
    with sync_playwright() as pw:
        br = pw.chromium.launch(executable_path="/usr/bin/google-chrome")
        pg = br.new_page()
        render(pg, f"""<style>{base_css(lang)}body{{width:{W}px;height:{H}px;background:
radial-gradient(90% 55% at 20% 0%,#14b8a655 0,transparent 60%),radial-gradient(80% 50% at 100% 100%,#6d5dfc55 0,transparent 60%),
linear-gradient(170deg,#0b1424,#060b12)}}</style>""", TMP / "bg.png", W, H, False)
        for key in ("b", "c"):
            l1, l2 = t[key]
            render(pg, f"""<style>{base_css(lang)}div{{width:{W}px;padding:0 56px;text-align:center;font-weight:{700 if rtl else 800};
font-size:{84 if rtl else 78}px;line-height:1.12;letter-spacing:{'0' if rtl else '-.03em'}}}span{{color:#5eead4}}</style>
<div>{l1}<br><span>{l2}</span></div>""", TMP / f"cap_{lang}_{key}.png", W, 260)
        render(pg, f"""<style>{base_css(lang)}body{{width:{W}px;height:{H}px;display:flex;flex-direction:column;align-items:center;justify-content:center;
background:radial-gradient(70% 45% at 50% 42%,#14b8a666 0,transparent 70%),linear-gradient(170deg,#0b1424,#060b12)}}
img{{width:300px;height:300px;border-radius:68px;box-shadow:0 30px 90px #14b8a688}}
h1{{font-size:{96 if rtl else 88}px;font-weight:{700 if rtl else 800};margin-top:70px;letter-spacing:{'0' if rtl else '-.03em'}}}
p{{font-size:{50 if rtl else 46}px;color:#b8c4d6;margin-top:22px;font-weight:600}}
.b{{margin-top:80px;padding:22px 46px;border-radius:99px;background:#fff;color:#04121a;font-size:40px;font-weight:{700 if rtl else 800}}}</style>
<img src="data:image/png;base64,{b64(ICON)}"><h1>{t['end1']}</h1><p>{t['end2']}</p>""", TMP / f"end_{lang}.png", W, H, False)
        br.close()
    # rounded-corner mask for the framed footage
    fw, fh = 700, int(700 * 2868 / 1320) // 2 * 2
    render_mask(fw, fh)
    return fw, fh

def render_mask(fw, fh):
    from PIL import Image, ImageDraw
    m = Image.new("L", (fw, fh), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, fw - 1, fh - 1], radius=86, fill=255)
    m.save(TMP / "mask.png")

def run(args):
    subprocess.run(["ffmpeg", "-v", "error", "-y"] + args, check=True)

def seg_full(lang, key, out):
    clip, ss, dur, sp = CUTS[key]
    run(["-ss", str(ss), "-t", str(dur), "-i", str(RAW / "video" / lang / f"{clip}.mov"),
         "-vf", f"setpts=PTS/{sp},tpad=stop_mode=clone:stop_duration=12,fps={FPS},scale={W}:-2,crop={W}:{H}:0:(ih-{H})/2,setsar=1",
         "-t", f"{dur/sp:.3f}", "-an", "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", str(out)])

def seg_framed(lang, key, out, fw, fh):
    clip, ss, dur, sp = CUTS[key]
    length = dur / sp
    x = (W - fw) // 2
    y = 330
    fc = (f"[1:v]setpts=PTS/{sp},tpad=stop_mode=clone:stop_duration=12,fps={FPS},scale={fw}:{fh},setsar=1[v];[v][2:v]alphamerge[r];"
          f"[0:v][r]overlay=x={x}:y='if(lt(t,0.7),{y}+(0.7-t)*(0.7-t)*1400,{y})':shortest=1[s];"
          f"[3:v]format=rgba,fade=in:st=0.25:d=0.5:alpha=1[c];"
          f"[s][c]overlay=x=0:y='if(lt(t,0.75),70+(0.75-t)*90,70)'[o]")
    run(["-loop", "1", "-t", f"{length:.3f}", "-i", str(TMP / "bg.png"),
         "-ss", str(ss), "-t", str(dur), "-i", str(RAW / "video" / lang / f"{clip}.mov"),
         "-loop", "1", "-t", f"{length:.3f}", "-i", str(TMP / "mask.png"),
         "-loop", "1", "-t", f"{length:.3f}", "-i", str(TMP / f"cap_{lang}_{key}.png"),
         "-filter_complex", fc, "-map", "[o]", "-t", f"{length:.3f}", "-r", str(FPS),
         "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", str(out)])

def seg_end(lang, out, length=3.4):
    run(["-loop", "1", "-t", str(length), "-i", str(TMP / f"end_{lang}.png"),
         "-vf", f"fps={FPS},scale={W*2}:{H*2},zoompan=z='1+0.0006*on':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=1:s={W}x{H}:fps={FPS},setsar=1",
         "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", str(out)])

def music(path, seconds, sr=48000):
    t = np.arange(int(seconds * sr)) / sr
    bpm = 104; beat = 60 / bpm
    chords = [[57, 60, 64], [53, 57, 60], [48, 52, 55], [55, 59, 62]]  # Am F C G
    def f(n): return 440 * 2 ** ((n - 69) / 12)
    out = np.zeros((len(t), 2))
    bar = beat * 4
    for i in range(int(seconds / bar) + 1):
        notes = chords[i % 4]
        s, e = int(i * bar * sr), min(len(t), int((i + 1) * bar * sr))
        tt = t[s:e] - i * bar
        env = np.minimum(1, tt / 0.4) * np.exp(-tt * 0.25)
        pad = sum(np.sin(2 * np.pi * f(n) * tt) + 0.3 * np.sin(2 * np.pi * f(n + 12) * tt + 0.5) for n in notes)
        out[s:e, 0] += 0.06 * env * pad
        out[s:e, 1] += 0.06 * env * pad * 0.95
        bass = np.sin(2 * np.pi * f(notes[0] - 12) * tt) * np.exp(-((tt % beat) * 3))
        out[s:e] += 0.10 * bass[:, None]
    for k in range(int(seconds / beat)):
        if k < 8: continue  # music builds after the intro
        s = int(k * beat * sr); n = min(int(0.25 * sr), len(t) - s)
        if n <= 0: break
        kt = np.arange(n) / sr
        kick = np.sin(2 * np.pi * (50 + 90 * np.exp(-kt * 30)) * kt) * np.exp(-kt * 14)
        out[s:s + n] += 0.32 * kick[:, None]
        hs = int((k + 0.5) * beat * sr); hn = min(int(0.05 * sr), len(t) - hs)
        if hn > 0:
            hat = np.random.randn(hn) * np.exp(-np.arange(hn) / sr * 90)
            out[hs:hs + hn] += 0.03 * hat[:, None]
    # whoosh on scene changes
    fade = np.minimum(1, t / 0.8) * np.minimum(1, (seconds - t) / 1.6)
    out *= fade[:, None]
    out /= max(1e-6, np.abs(out).max()) / 0.8
    data = (out * 32767).astype(np.int16)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(sr); w.writeframes(data.tobytes())

def build(lang, fw, fh):
    a, b, c, e = (TMP / f"{lang}_{k}.mp4" for k in "abce")
    seg_full(lang, "a", a); seg_framed(lang, "b", b, fw, fh); seg_framed(lang, "c", c, fw, fh); seg_end(lang, e)
    durs = [float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                           "-of", "csv=p=0", str(p)])) for p in (a, b, c, e)]
    x = 0.45
    o1 = durs[0] - x; o2 = o1 + durs[1] - x; o3 = o2 + durs[2] - x
    total = o3 + durs[3]
    wav = TMP / "music.wav"; music(wav, total)
    out = OUT / lang / "01-preview.mp4"
    out.parent.mkdir(parents=True, exist_ok=True)
    fc = (f"[0][1]xfade=transition=smoothup:duration={x}:offset={o1:.3f}[x1];"
          f"[x1][2]xfade=transition=slideleft:duration={x}:offset={o2:.3f}[x2];"
          f"[x2][3]xfade=transition=fade:duration={x}:offset={o3:.3f},format=yuv420p[v]")
    run(["-i", str(a), "-i", str(b), "-i", str(c), "-i", str(e), "-i", str(wav), "-filter_complex", fc,
         "-map", "[v]", "-map", "4:a", "-r", str(FPS), "-c:v", "libx264", "-profile:v", "high", "-level", "4.0",
         "-b:v", "10M", "-maxrate", "12M", "-bufsize", "20M", "-pix_fmt", "yuv420p",
         "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-shortest", "-movflags", "+faststart", str(out)])
    print(out, f"{total:.2f}s")

if __name__ == "__main__":
    for lang in sys.argv[4:] or ["en", "ar"]:
        plan(lang)
        fw, fh = assets(lang)
        build(lang, fw, fh)
