"""Pages with every way a website can ask iOS to install an app. usage: server.py <port>"""
import http.server, sys
I = "itms-services://?action=download-manifest&amp;url=https://example.com/a.plist"
PAGE = f"""<!doctype html><title>links</title><meta name=viewport content="width=device-width">
<a id=mail href="mailto:a@example.com">mail</a> <a id=store href="itms-apps://apps.apple.com/app/id6840929992">store</a>
<a id=install href="{I}">install</a> <a id=upper href="{I.replace('itms-services', 'ITMS-Services')}">upper</a>
<a id=blank target=_blank href="{I}">blank</a> <a id=redirect href="/redirect">redirect</a>
<script>
const I = document.getElementById("install").href
function go(n) {{
  if (n == "window") window.open(I)
  else if (n == "location") location.href = I
  else if (n == "frame") {{ const f = document.createElement("iframe"); f.src = I; document.body.append(f) }}
  else document.getElementById(n).click()
}}
</script>"""
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/redirect":
            self.send_response(302); self.send_header("Location", I.replace("&amp;", "&")); self.send_header("Content-Length", "0"); self.end_headers(); return
        b = PAGE.encode(); self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
