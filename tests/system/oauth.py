"""An authorization server for the tests: /authorize shows a form, which sends the user back to the app with a code."""
import http.server
import threading
import urllib.parse

PAGE = """<!doctype html><title>Sign in</title><meta name=viewport content="width=device-width">
<h1>{title}</h1><form action=/grant><input type=hidden name=state value="{state}">
<label>Name <input name=user autocapitalize=off></label> <button>Allow</button></form>"""


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        if url.path == "/grant":
            self.send_response(302)
            self.send_header("Set-Cookie", f"user={query['user']}; Max-Age=3600; Path=/")
            back = urllib.parse.urlencode({"code": "code-for-" + query["user"], "state": query["state"]})
            self.send_header("Location", "systemtest-auth://callback?" + back)
            self.end_headers()
            return
        user = self.headers.get("Cookie", "").partition("user=")[2]
        body = PAGE.format(title=f"Welcome back, {user}" if user else "Who are you?", state=query.get("state", "")).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def serve(port=0):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


if __name__ == "__main__":
    serve(8765)
    threading.Event().wait()
