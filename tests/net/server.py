"""An HTTP server for the network checks: prints http://<this Mac's address>:<port> as its first line, an address that isn't
the loopback's, then the path of each request. /slow answers after a minute, /redirect sends to /end, /broken answers 500, /auth asks for a password, all else is a page."""
import http.server
import socket
import time


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        print(self.path, flush=True)
        if self.path == "/slow":
            time.sleep(60)
        body = b"<title>A page</title><h1>Hello</h1>"
        locked = self.path == "/auth" and not self.headers["Authorization"]
        self.send_response(401 if locked else {"/redirect": 302, "/broken": 500}.get(self.path, 200))
        if locked:
            self.send_header("WWW-Authenticate", 'Basic realm="test"')
        self.send_header("Location", "/end")
        self.send_header("Cache-Control", "max-age=600")
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
    probe.connect(("192.0.2.1", 9))   # sends nothing, but chooses the way out
    address = probe.getsockname()[0]
server = http.server.ThreadingHTTPServer(("", 0), Handler)
print(f"http://{address}:{server.server_port}", flush=True)
server.serve_forever()
