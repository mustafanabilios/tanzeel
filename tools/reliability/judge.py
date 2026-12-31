import hashlib, json, os, re, sys
log, scenario, media, mode = sys.argv[1:5]
rows, marks, plays, extras = [], {}, [], 0
text = open(log, errors="ignore").read()
try: stats = json.load(open("stats.json"))
except (OSError, ValueError): stats = {}
relaunched = False
for line in open(log, errors="ignore"):
    if line.strip() in ("AWAY", "BACK"): marks[line.strip()] = len(rows); continue
    m = re.match(r"(\d+) PLAY phase=(\w+) at=(-?[\d.]+|nan)", line)
    if m:
        if m[3] != "nan": plays.append((int(m[1]), m[2], float(m[3]), len(rows)))
        continue
    m = re.search(r"extras=(\d+)", line)
    if m: extras = max(extras, int(m[1]))
    m = re.match(r"(\d+) state=(\w+)(?: percent=([\d.]+) bytes=(-?\d+) speed=(\d+))?(.*)", line)
    if line.startswith("0 RELAUNCHED") or "RELAUNCHED" in line: relaunched = True
    if m: rows.append((int(m[1]), m[2], float(m[3] or 0), int(m[5] or 0), m[6]))
if not rows: print("RESULT", scenario, mode, "NO DATA"); sys.exit(1)
stall = since = 0; last = -1.0; zero = back = 0
for n, (t, state, pct, speed, rest) in enumerate(rows):
    if "Merging" in rest or "put together" in rest or n in marks.values() or t < since: since = t
    if pct > last: stall = max(stall, t - since if last >= 0 else 0); since = t
    if pct < last - 0.5: back += 1
    last = max(last, pct)
    if state == "downloading" and speed == 0 and pct > 0 and "note=-" in rest: zero += 1
t, state, pct, _, rest = rows[-1]
ok = state == "completed"; check = "-"
if ok:
    path = rest.split(" file=", 1)[1].strip(); kind, name = scenario.split("/")
    if not name.endswith("m3u8"):
        ok = hashlib.sha256(open(path, "rb").read()).hexdigest() == open(os.path.join(media, ({"changed": "changed", "nameless": "changed", "grown": "grown"}.get(kind) or name.split(".")[0]) + ".sha256")).read()
        check = "bytes identical" if ok else "BYTES DIFFER"
    else: check = f"{os.path.getsize(path)} bytes"
extra = ""
if ok and stats and not name.endswith("m3u8"):
    size = os.path.getsize(path) * (2 if mode == "two" else 1)
    extra += f" sent={stats['sent'] / size:.2f}x"
if scenario.startswith(("uneven", "strict", "narrow", "bucket")):
    # How steady: the share of the time (5 s windows) spent at less than a quarter of the average speed.
    got = {}
    for m in re.finditer(r"(?m)^(\d+) state=downloading percent=[\d.]+ bytes=(\d+) speed=(\d+)", text): got[int(m[1])] = (int(m[2]), int(m[3]))
    at = sorted(got); rates = []
    for x in at:
        before = [y for y in at if x - 6 <= y <= x - 4]
        if before: rates.append((got[x][0] - got[before[0]][0]) / (x - before[0]))
    if rates:
        mean = got[at[-1]][0] / max(1, at[-1] - at[0]); rates.sort()
        shown = [got[x][1] for x in at if got[x][1] > 0]; flips = sum(1 for p, q in zip(shown, shown[1:]) if max(p, q) > 4 * max(1, min(p, q)))
        extra += f" average={mean/1000:.0f}KB/s median={rates[len(rates)//2]/1000:.0f}KB/s crawling={100*sum(r < mean/4 for r in rates)/len(rates):.0f}%_of_time jumps_shown={flips}"
    extra += f" requests={stats.get('requests')} refused={stats.get('refused')}"
if mode.startswith("limit"):
    # What left the server, second by second: at the limit while the app runs, never standing still.
    limit = int(mode.split("=")[1]) * 1024; sent = {int(k): v for k, v in stats.get("second", {}).items()}
    if sent:
        a, b = min(sent), max(sent); flow = [sent.get(s, 0) for s in range(a, b + 1)]
        tens = [sum(flow[i:i + 10]) / 10 for i in range(5, max(6, len(flow) - 10))]
        # The middle one of all ten-second averages: the start (finding the right number of
        # connections) and the last parts are slower, and that is not what the limit is about.
        steady = sorted(tens)[len(tens) // 2]
        extra += f" limit={limit//1024} steady={steady/1024:.0f} average={sum(flow)/len(flow)/1024:.0f}KB/s fastest_ten_seconds={max(tens)/1024:.0f} slowest_ten={min(tens)/1024:.0f}"
        if mode.startswith("limit=") and not (0.8 * limit < steady < 1.2 * limit and max(tens) < 1.5 * limit): ok = False
if extras: extra += f" extras_max={extras}"
if scenario.startswith(("busy", "once")):
    extra += f" asked_too_early={stats.get('early')}"
    if stats.get("early"): ok = False
if mode == "two" and extras > 16: ok = False
if mode in ("mergekill", "full"):
    extra += f" sent_again={stats.get('since_mark')} bytes"
    if stats.get("since_mark", 1) or (mode == "mergekill" and not relaunched) or (mode == "full" and "FULL" not in text): ok = False
if mode.startswith("refresh"):
    said = re.search(r"REFRESH outcome=(\w+)", text); said = said[1] if said else "none"
    extra += f" refresh={said}"
    if said != ("refreshed" if mode == "refresh=relinked" else "differentFile"): ok = False
    if mode == "refresh=relinked" and stats.get("sent", 0) > 1.4 * os.path.getsize(path): ok = False
if "AWAY" in marks and mode != "mergekill":
    before = rows[marks["AWAY"] - 1][2]; after = rows[min(marks["BACK"], len(rows) - 1)][2]
    settled = max(r[2] for r in rows[marks["BACK"]:marks["BACK"] + 6]) if rows[marks["BACK"]:] else after
    extra += f" left_at={before}% first_seen_back={after}% after_5s={settled}%"
    if "kill" in mode:
        extra += f" reopened={relaunched}"
        ok = ok and relaunched and marks["BACK"] < len(rows)
    if settled < before - 1: ok = False; extra += " LOST PROGRESS"
if mode == "play":
    moving = [p for p in plays if p[2] > 1]
    first = moving[0][3] if moving else None
    early = first is not None and rows[max(0, first - 1)][2] < 90
    top = max((p[2] for p in plays), default=0)
    extra += f" played_to={top:.0f}s first_picture_at={rows[max(0, first-1)][2] if first else '-'}%_arrived unplayable={any(p[1]=='unplayable' for p in plays)}"
    if not early or top < 15: ok = False
print(f"RESULT {scenario}{'#' + mode if mode else ''} {'PASS' if ok else 'FAIL'} state={state} at={pct}% time={t}s longest_freeze={stall}s zero_speed={zero}s went_back={back} {check}{extra}")
if not ok: print("   last:", rest.strip()[:300])
sys.exit(0 if ok else 1)
