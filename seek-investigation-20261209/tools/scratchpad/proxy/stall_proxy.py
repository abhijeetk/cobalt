# Proxy to 127.0.0.1:8080. Once ARM seconds have passed since the first
# segment request, each media segment request sleeps DELAY seconds, which
# starves AVPlayer's buffer and forces a playback stall.
import http.server, urllib.request, time, sys
ARM, DELAY = float(sys.argv[1]), float(sys.argv[2])
T0 = [None]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        sys.stderr.write('REQ %.1f %s\n' % (time.time(), self.path))
        is_seg = self.path.endswith('.ts') or '.ts?' in self.path or self.path.endswith('.aac') or self.path.endswith('.mp4')
        if is_seg:
            if T0[0] is None: T0[0] = time.time()
            if time.time() - T0[0] > ARM:
                sys.stderr.write('DELAY %s\n' % self.path); time.sleep(DELAY)
        try:
            r = urllib.request.urlopen('http://127.0.0.1:8080' + self.path)
            body = r.read(); self.send_response(r.status)
            self.send_header('Content-Type', r.headers.get('Content-Type','application/octet-stream'))
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        except Exception as e:
            self.send_response(404); self.end_headers()
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8091), H).serve_forever()
