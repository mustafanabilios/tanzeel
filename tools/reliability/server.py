#!/usr/bin/env python3
"""A server that misbehaves on purpose, to test Tanzeel's transfer engines.
/<scenario>/master.m3u8 → stream      /<scenario>/file.bin → 24 MB ranged file      big.bin → 74 MB
clean      nothing wrong
hang       some requests send half the bytes, then go silent (socket stays open)
silent     some requests are accepted and never answered
drop       some requests are cut halfway
hiccup     isolated 503 / 403 answers, each fixed on the next try
capped     every connection is slow (what Turbo is for)
shared     all connections together get one slow line (a router limit: Turbo can't help)
expire     segment links stop working after a while; the playlist hands out new ones
changed    a third of the way in, the file is replaced by another version of the same size
grown      … by a longer version
nodes      two mirrors taking turns: the same file, different ETags
noisy      a new ETag with every answer
plain      no ETag and no date at all
nameless   the same, and the file is replaced by another version on the way
relinked   the same file as clean, on a new link with another ETag
other      a different file of the same size
busy       "429, come back in 20 seconds" in the middle; busydate says it as a date
once       no ranges, and the first real request gets "503, come back in 8 seconds"
flaky      no ranges, and the first two requests get a 503 without a time
uneven     every request gets its own speed: some fly, most crawl for as long as they last (a bad link)
strict     the same, and for the first 25 s more than two connections at once get a 403; later six may
narrow     never more than two connections at once, each at a decent speed
quick      4 MB/s per connection (for the speed limit)
bucket     a quick start, then a tiny line for everybody together: a new connection never helps
Each fault happens once per segment/range, so a healthy client always finishes.
/mark starts counting again, /stats says what was sent since the start and since the mark."""
import email.utils, http.server, hashlib, json, os, re, sys, threading, time
MEDIA, PORT = sys.argv[1], int(sys.argv[2])
RATE = 350_000  # bytes/s per connection
RATES = {"capped": 90_000, "quick": 4_000_000}  # a site that limits each connection
SHARED = 700_000  # bytes/s for everybody together
SIZE = 24 << 20
def noise(seed, size): return b"".join(hashlib.sha256(f"{seed}{i}".encode()).digest() for i in range(size // 32))
BLOB = noise("", SIZE)
SECOND = noise("second", SIZE)
LONGER = SECOND + noise("tail", 2 << 20)
def note_hash(name, data): open(os.path.join(MEDIA, name + ".sha256"), "w").write(hashlib.sha256(data).hexdigest())
BIG = BLOB + SECOND + LONGER
note_hash("big", BIG); note_hash("file", BLOB); note_hash("changed", SECOND); note_hash("grown", LONGER)
FILM = os.path.join(MEDIA, "film.mp4")
if os.path.exists(FILM): note_hash("film", open(FILM, "rb").read())
seen, lock, token = {}, threading.Lock(), {}
second = {}  # bytes that left in each second, for the speed limit
stats = {"refused": 0, "sent": 0, "requests": 0, "early": 0, "since_mark": 0, "requests_since_mark": 0}
switched, busy, line = {}, {}, [0.0]
T0 = time.time()
PATTERN = [1, 0, 0, 1, 0, 0, 0]  # uneven, strict: which requests fly
FLY, CRAWL = 2_500_000, 16_000
live, turn = {}, {}
def room(sc):
    """How many connections at once this scenario takes right now."""
    if sc == "narrow": return 2
    if sc == "strict": return 2 if time.time() - switched.setdefault("strict", time.time()) < 25 else 6
    return 10 ** 6

def first(key):
    with lock:
        seen[key] = seen.get(key, 0) + 1
        return seen[key] == 1

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def note(self, what): print(f"{time.time()-T0:7.1f} {self.path[:70]} {self.headers.get('Range','')} {what}", flush=True)
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        try: self.serve()
        except (BrokenPipeError, ConnectionResetError): self.note("client closed")
    def error(self, code, **headers):
        self.note(f"{code} {headers.get('Retry_After', '')}"); body = b"<html>no</html>"
        self.send_response(code); self.send_header("Content-Length", str(len(body)))
        for k, v in headers.items(): self.send_header(k.replace("_", "-"), str(v))
        self.end_headers(); self.wfile.write(body)
    def say(self, value):
        body = json.dumps(value).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def push(self, sc, data):
        """Sends one block at the speed this scenario allows."""
        if sc == "shared":
            with lock:
                line[0] = max(line[0], time.time()) + len(data) / SHARED; wait = line[0] - time.time()
            time.sleep(max(0, wait))
        if sc == "bucket" and stats["sent"] > 6 << 20:
            with lock:
                line[0] = max(line[0], time.time()) + len(data) / 60_000; wait = line[0] - time.time()
            time.sleep(max(0, wait))
        self.wfile.write(data); self.wfile.flush()
        with lock: stats["sent"] += len(data); stats["since_mark"] += len(data)
        with lock: at = int(time.time() - T0); second[at] = second.get(at, 0) + len(data)
        if sc != "shared": time.sleep(len(data) / getattr(self, "speed", RATES.get(sc, RATE)))
    def version(self, sc, name, blob):
        """The file this scenario serves right now, and its ETag."""
        if name != "file.bin": return blob, f'"{name}-{len(blob)}"'
        if sc in ("changed", "grown", "nameless"):
            with lock:
                if stats["sent"] > 8 << 20 and sc not in switched: switched[sc] = True; print("=== NEW VERSION", flush=True)
            if switched.get(sc): return (LONGER, '"v2"') if sc == "grown" else (SECOND, '"v2"')
            return BLOB, '"v1"'
        if sc in ("nodes", "noisy"): return BLOB, f'"node{stats["requests"] % (2 if sc == "nodes" else 10**9)}"'
        if sc == "relinked": return BLOB, '"fresh"'
        if sc == "other": return SECOND, '"other"'
        return BLOB, f'"{name}-{len(BLOB)}"'
    def serve(self):
        if self.path == "/stats": return self.say({**stats, "second": second})
        if self.path == "/mark":
            with lock: stats["since_mark"] = stats["requests_since_mark"] = 0
            print("=== MARK", flush=True); return self.say({**stats, "second": second})
        m = re.match(r"/(\w+)/(?:t(\d+)/)?([\w.\-]+)", self.path)
        if not m: return self.error(404)
        sc, tok, name = m.groups()
        with lock: stats["requests"] += 1; stats["requests_since_mark"] += 1
        if name.endswith(".m3u8"):
            text = open(os.path.join(MEDIA, name)).read()
            if name == "media.m3u8":
                with lock: token[sc] = [token.get(sc, [0])[0] + 1, time.time()]
                text = re.sub(r"(?m)^(seg\d+\.ts)$", lambda x: f"t{token[sc][0]}/{x.group(1)}", text)
            body = text.encode(); self.note("playlist")
            self.send_response(200); self.send_header("Content-Type", "application/vnd.apple.mpegurl")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body); return
        blob = BLOB if name == "file.bin" else BIG if name == "big.bin" else open(os.path.join(MEDIA, name), "rb").read()
        blob, etag = self.version(sc, name, blob)
        ranges = sc not in ("once", "flaky")
        a, b, status = 0, len(blob) - 1, 200
        r = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if r and not ranges:
            # The check before starting: this server knows nothing about ranges.
            self.note("range ignored"); r = None; small = True
        else: small = False
        wanted = self.headers.get("If-Range")
        if r and wanted and wanted != etag: self.note(f"If-Range {wanted} is not {etag}: whole file"); r = None
        if r:
            if int(r[1]) >= len(blob): return self.error(416)
            a = int(r[1]); b = min(b, int(r[2]) if r[2] else b); status = 206
        probe = self.command == "HEAD" or b - a < 4096 or small or (ranges and not name.endswith(".ts") and not r and not wanted)
        n = int(re.search(r"(\d+)", name)[1]) if name.endswith(".ts") else a // (1 << 20)
        fault = None
        if sc in ("busy", "busydate") and (status == 206 or name.endswith(".ts")):
            now = time.time(); late = wait = 0
            with lock:
                if sc not in busy and stats["sent"] > (2 << 20 if name.endswith(".ts") else 6 << 20): busy[sc] = (now, now + 20); print("=== BUSY for 20 s", flush=True)
                if sc in busy and now < busy[sc][1] - 0.3:
                    wait = busy[sc][1] - now
                    if now > busy[sc][0] + 3: stats["early"] += 1; late = 1
            if wait:
                if late: self.note("EARLY")
                return self.error(429, Retry_After=email.utils.formatdate(busy[sc][1] + 1, usegmt=True) if sc == "busydate" else int(wait) + 1)
        if not probe:
            if sc == "expire" and name.endswith(".ts"):
                cur, born = token[sc]
                if int(tok or 0) != cur or time.time() - born > 9: return self.error(403)
            if sc in ("hang", "silent", "drop", "hiccup") and n % 4 == 2 and first((sc, name, n)): fault = sc
            if sc == "once":
                with lock:
                    if sc not in busy: busy[sc] = (time.time(), time.time() + 8)
                    early = time.time() < busy[sc][1] - 0.3; again = early and time.time() > busy[sc][0] + 0.5
                    if again: stats["early"] += 1
                if early: return self.error(503, Retry_After=8)
            if sc == "flaky" and seen.get(sc, 0) < 2: first(sc); return self.error(503)
        counted = not probe and sc in ("uneven", "strict", "narrow")
        if counted:
            with lock:
                live[sc] = live.get(sc, 0) + 1; crowd = live[sc] > room(sc)
                if crowd: live[sc] -= 1; stats["refused"] += 1
                elif sc != "narrow": self.speed = FLY if PATTERN[turn.get(sc, 0) % len(PATTERN)] else CRAWL; turn[sc] = turn.get(sc, 0) + 1
            if crowd: return self.error(403)
        try: self.send_blob(sc, name, blob, etag, a, b, status, ranges, fault)
        finally:
            if hasattr(self, "speed"): del self.speed
            if counted:
                with lock: live[sc] -= 1
    def send_blob(self, sc, name, blob, etag, a, b, status, ranges, fault):
        if fault == "hiccup": return self.error(503 if n % 8 == 2 else 403)
        if fault == "silent": self.note("SILENT"); time.sleep(900); return
        data = blob[a:b + 1]
        self.send_response(status); self.send_header("Content-Type", "video/mp2t" if name.endswith(".ts") else "application/octet-stream")
        if ranges: self.send_header("Accept-Ranges", "bytes")
        if ranges and sc not in ("plain", "nameless"): self.send_header("ETag", etag)
        self.send_header("Content-Length", str(len(data)))
        if status == 206: self.send_header("Content-Range", f"bytes {a}-{b}/{len(blob)}")
        self.end_headers()
        if self.command == "HEAD": return
        stop = len(data) // 2 if fault else len(data); step = 4096 if getattr(self, "speed", RATE) == CRAWL or sc == "bucket" else 32768
        for i in range(0, stop, step): self.push(sc, data[i:min(i + step, stop)])
        if fault == "hang": self.note("HANG"); time.sleep(900); return
        if fault == "drop": self.note("DROP"); self.connection.close(); self.close_connection = True; return
        self.note(f"ok {status} {len(data)}")

class S(http.server.ThreadingHTTPServer):
    daemon_threads = True; request_queue_size = 64
    def handle_error(self, request, client_address): pass  # a client that hung up
S(("127.0.0.1", PORT), H).serve_forever()
