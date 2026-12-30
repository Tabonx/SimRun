import json, sys, http.server, socketserver, threading

records = {} # recordName -> {recordType, fields, changeTag, deleted}
changelog = [] # list of (seq, recordName)
lock = threading.Lock()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(length).decode() or "{}")
        with lock:
            if self.path == "/modify":
                saved = []
                conflicts = []
                for rec in body.get("save", []):
                    rn = rec["recordName"]
                    client_tag = rec.get("changeTag")
                    existing = records.get(rn)
                    if existing and not existing.get("deleted") and client_tag != existing["changeTag"]:
                        conflicts.append({
                            "recordName": rn,
                            "serverRecord": existing,
                            "clientRecord": rec,
                        })
                    else:
                        new_tag = str(int(existing["changeTag"]) + 1) if existing else "1"
                        stored = {
                            "recordName": rn,
                            "recordType": rec["recordType"],
                            "fields": rec["fields"],
                            "changeTag": new_tag,
                            "deleted": False,
                        }
                        records[rn] = stored
                        changelog.append((len(changelog) + 1, rn))
                        saved.append(stored)
                resp = {"saved": saved, "conflicts": conflicts, "token": len(changelog)}
            elif self.path == "/fetch":
                since = int(body.get("token", 0))
                changed_names = []
                for seq, rn in changelog:
                    if seq > since and rn not in changed_names:
                        changed_names.append(rn)
                resp = {"changed": [records[rn] for rn in changed_names], "token": len(changelog)}
            else:
                resp = {"error": "unknown"}
        data = json.dumps(resp).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

port = int(sys.argv[1])
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(("127.0.0.1", port), Handler) as httpd:
    print(f"FAKE_CK_READY:{port}", flush=True)
    httpd.serve_forever()
