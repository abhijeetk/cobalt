# Proxy to 127.0.0.1:8080. Serves the first FREE media segments at full
# speed, then delays every later segment by DELAY seconds to force a stall.
import http.server, urllib.request, time, sys, threading
FREE, DELAY = int(sys.argv[1]), float(sys.argv[2])
N = [0]; L = threading.Lock()
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith('.ts'):
            with L: N[0] += 1; n = N[0]
            if n > FREE:
                sys.stderr.write('DELAY %d %.1f %s\n' % (n, time.time(), self.path)); sys.stderr.flush(); time.sleep(DELAY)
        try:
            r = urllib.request.urlopen('http://127.0.0.1:8080' + self.path); body = r.read()
            self.send_response(r.status); self.send_header('Content-Type', r.headers.get('Content-Type','application/octet-stream'))
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        except Exception:
            try: self.send_response(404); self.end_headers()
            except Exception: pass
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8091), H).serve_forever()
