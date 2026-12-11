# [ABHIJEET] PROBE helper. Proxy to 127.0.0.1:8080 on 8092 that adds
# EXT-X-PROGRAM-DATE-TIME to media playlists, so AVPlayerItem.currentDate
# is mapped to a date.
import http.server, urllib.request
TAG = b'#EXT-X-PROGRAM-DATE-TIME:2026-12-10T00:00:00.000Z\n'
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        try:
            r = urllib.request.urlopen('http://127.0.0.1:8080' + self.path); body = r.read()
            if self.path.endswith('.m3u8') and b'#EXTINF' in body:
                i = body.index(b'#EXTINF'); body = body[:i] + TAG + body[i:]
            self.send_response(r.status); self.send_header('Content-Type', r.headers.get('Content-Type','application/octet-stream'))
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        except Exception:
            try: self.send_response(404); self.end_headers()
            except Exception: pass
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8092), H).serve_forever()
