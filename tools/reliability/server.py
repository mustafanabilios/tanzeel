#!/usr/bin/env python3
"""A server that misbehaves on purpose, to test Tanzeel's transfer engines.
/<scenario>/master.m3u8 → stream      /<scenario>/file.bin → 24 MB ranged file
clean      nothing wrong
hang       some requests send half the bytes, then go silent (socket stays open)
silent     some requests are accepted and never answered
drop       some requests are cut halfway
hiccup     isolated 503 / 403 answers, each fixed on the next try
capped     every connection is slow (what Turbo is for)
expire     segment links stop working after a while; the playlist hands out new ones
Each fault happens once per segment/range, so a healthy client always finishes."""
import http.server, hashlib, os, re, sys, threading, time
MEDIA, PORT = sys.argv[1], int(sys.argv[2])
RATE = 350_000  # bytes/s per connection
RATES = {"capped": 90_000}  # a site that limits each connection
SIZE = 24 << 20
BLOB = b"".join(hashlib.sha256(str(i).encode()).digest() for i in range(SIZE // 32))
open(os.path.join(MEDIA, "file.sha256"), "w").write(hashlib.sha256(BLOB).hexdigest())
FILM = os.path.join(MEDIA, "film.mp4")
if os.path.exists(FILM): open(os.path.join(MEDIA, "film.sha256"), "w").write(hashlib.sha256(open(FILM, "rb").read()).hexdigest())
seen, lock, token = {}, threading.Lock(), {}
T0 = time.time()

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
    def error(self, code):
        self.note(code); body = b"<html>no</html>"
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def serve(self):
        m = re.match(r"/(\w+)/(?:t(\d+)/)?([\w.\-]+)", self.path)
        if not m: return self.error(404)
        sc, tok, name = m.groups()
        if name.endswith(".m3u8"):
            text = open(os.path.join(MEDIA, name)).read()
            if name == "media.m3u8":
                with lock: token[sc] = [token.get(sc, [0])[0] + 1, time.time()]
                text = re.sub(r"(?m)^(seg\d+\.ts)$", lambda x: f"t{token[sc][0]}/{x.group(1)}", text)
            body = text.encode(); self.note("playlist")
            self.send_response(200); self.send_header("Content-Type", "application/vnd.apple.mpegurl")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body); return
        blob = BLOB if name == "file.bin" else open(os.path.join(MEDIA, name), "rb").read()
        a, b, status = 0, len(blob) - 1, 200
        r = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if r: a = int(r[1]); b = min(b, int(r[2]) if r[2] else b); status = 206
        probe = self.command == "HEAD" or b - a < 4096 or (not name.endswith(".ts") and not r)
        n = int(re.search(r"(\d+)", name)[1]) if name.endswith(".ts") else a // (1 << 20)
        fault = None
        if not probe:
            if sc == "expire" and name.endswith(".ts"):
                cur, born = token[sc]
                if int(tok or 0) != cur or time.time() - born > 9: return self.error(403)
            if sc in ("hang", "silent", "drop", "hiccup") and n % 4 == 2 and first((sc, name, n)): fault = sc
        if fault == "hiccup": return self.error(503 if n % 8 == 2 else 403)
        if fault == "silent": self.note("SILENT"); time.sleep(900); return
        data = blob[a:b + 1]
        self.send_response(status); self.send_header("Content-Type", "video/mp2t" if name.endswith(".ts") else "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes"); self.send_header("ETag", f'"{name}-{len(blob)}"')
        self.send_header("Content-Length", str(len(data)))
        if status == 206: self.send_header("Content-Range", f"bytes {a}-{b}/{len(blob)}")
        self.end_headers()
        if self.command == "HEAD": return
        stop = len(data) // 2 if fault else len(data); step = 32768
        for i in range(0, stop, step):
            self.wfile.write(data[i:min(i + step, stop)]); self.wfile.flush(); time.sleep(step / RATES.get(sc, RATE))
        if fault == "hang": self.note("HANG"); time.sleep(900); return
        if fault == "drop": self.note("DROP"); self.connection.close(); self.close_connection = True; return
        self.note(f"ok {len(data)}")

class S(http.server.ThreadingHTTPServer): daemon_threads = True; request_queue_size = 64
S(("127.0.0.1", PORT), H).serve_forever()
