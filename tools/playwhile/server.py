"""Serves media as if it were still arriving: a byte/segment that hasn't "arrived" yet is held
until it does. Arrival starts at 50 % and grows; `tail` = the end of the file came first."""
import http.server, os, re, sys, time
M = sys.argv[1]; START = {}; LOG = open("play-server.log", "w", buffering=1)
def have(kind, total, secs):  # how many bytes/segments are here now
    t0 = START.setdefault(kind, time.time())
    return total * min(1.0, 0.5 + (time.time() - t0) / secs)
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        try: self.go()
        except (BrokenPipeError, ConnectionResetError): pass
    def go(self):
        kind, name = self.path.strip("/").split("/", 1); data = open(os.path.join(M, name), "rb").read(); n = len(data)
        if name.endswith(".ts"):
            i = int(re.search(r"\d+", name)[0]); t = time.time()
            while i >= have(kind, 16, 80): time.sleep(.1)
            LOG.write(f"{kind} {name} held {time.time()-t:.1f}s\n")
        a, b, st = 0, n - 1, 200
        r = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if r: a = int(r[1]); b = min(n - 1, int(r[2]) if r[2] else n - 1); st = 206
        self.send_response(st); self.send_header("Accept-Ranges", "bytes"); self.send_header("Content-Length", str(b - a + 1))
        self.send_header("Content-Type", {"m3u8": "application/vnd.apple.mpegurl", "ts": "video/mp2t", "mp4": "video/mp4"}[name.rsplit(".")[-1]])
        if st == 206: self.send_header("Content-Range", f"bytes {a}-{b}/{n}")
        self.end_headers()
        if self.command == "HEAD": return
        LOG.write(f"{kind} {name} {a}-{b}\n"); p = a
        while p <= b:
            if name.endswith(".mp4"):
                while p >= have(kind, n, 80) and not ("tail" in kind and p >= n - (1 << 20)): time.sleep(.1)
            q = min(b + 1, p + 65536); self.wfile.write(data[p:q]); p = q
class S(http.server.ThreadingHTTPServer): daemon_threads = True
S(("127.0.0.1", 8077), H).serve_forever()
