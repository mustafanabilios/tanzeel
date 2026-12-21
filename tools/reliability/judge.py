import hashlib, os, re, subprocess, sys
log, scenario, media = sys.argv[1:4]
rows = []
for line in open(log, errors="ignore"):
    m = re.match(r"(\d+) state=(\w+)(?: percent=([\d.]+) bytes=(-?\d+) speed=(\d+))?(.*)", line)
    if m: rows.append((int(m[1]), m[2], float(m[3] or 0), int(m[5] or 0), m[6]))
if not rows: print("RESULT", scenario, "NO DATA"); sys.exit(1)
# Longest time the bar did not move, and seconds shown at 0 KB/s while transferring.
stall = since = 0; last = -1.0; zero = back = 0
for t, state, pct, speed, _ in rows:
    if "Merging" in _: since = t
    if pct > last: stall = max(stall, t - since if last >= 0 else 0); since = t
    if pct < last - 0.5: back += 1
    last = max(last, pct)
    if state == "downloading" and speed == 0 and pct > 0 and "Merging" not in _: zero += 1
stall = max(stall, rows[-1][0] - since)
t, state, pct, _, rest = rows[-1]
ok = state == "completed"; check = "-"
if ok:
    path = rest.split(" file=", 1)[1].strip()
    if scenario.endswith("file.bin"):
        ok = hashlib.sha256(open(path, "rb").read()).hexdigest() == open(os.path.join(media, "file.sha256")).read()
        check = "bytes identical" if ok else "BYTES DIFFER"
    else: check = f"{os.path.getsize(path)} bytes"
print(f"RESULT {scenario} {'PASS' if ok else 'FAIL'} state={state} at={pct}% time={t}s longest_freeze={stall}s zero_speed={zero}s went_back={back} {check}")
if not ok: print("   last:", rest.strip()[:300])
sys.exit(0 if ok else 1)
