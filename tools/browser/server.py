"""A small site with everything that used to stop the in-app browser. usage: server.py <port>"""
import base64, hashlib, http.server, re, sys
FILE = b"".join(hashlib.sha256(str(i).encode()).digest() for i in range(96 * 1024))  # 3 MB
GOOD = "Basic " + base64.b64encode("mona:s3cret:x".encode()).decode()
def page(title, body=""):
    return f"<!doctype html><title>{title}</title><meta name=viewport content='width=device-width'><body>{body}".encode()
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def answer(self, body, kind="text/html; charset=utf-8", code=200, **more):
        self.send_response(code); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body)))
        for k, v in more.items(): self.send_header(k.replace("_", "-"), v)
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        path = self.path.split("?")[0]
        if path.startswith("/secret"):
            if self.headers.get("Authorization") != GOOD:
                print("401", path, "with" if self.headers.get("Authorization") else "without", flush=True)
                return self.answer(page("closed"), code=401, WWW_Authenticate='Basic realm="files"')
            if path.endswith(".bin"):
                m = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range", ""))
                if not m: return self.answer(FILE, "application/octet-stream", Accept_Ranges="bytes", ETag='"v1"')
                a, b = int(m[1]), min(int(m[2] or len(FILE) - 1), len(FILE) - 1)
                return self.answer(FILE[a:b + 1], "application/octet-stream", 206, Accept_Ranges="bytes", ETag='"v1"', Content_Range=f"bytes {a}-{b}/{len(FILE)}")
            return self.answer(page("secret"))
        if path == "/ua": return self.answer(page("ua " + self.headers.get("User-Agent", "")))
        if path == "/many": return self.answer(page("many", "".join(f"<a href='/f/{i}.zip'>file {i}</a> " for i in range(120))))
        self.answer(page("page " + path))
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
