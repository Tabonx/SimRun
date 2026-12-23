"""A minimal MCP client: starts `simrun mcp` and speaks JSON-RPC with it over stdio."""
import json
import queue
import subprocess
import threading


class Client:
    def __init__(self, command):
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.messages = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.last_id = 0

    def _read(self):
        for line in self.process.stdout:
            self.messages.put(json.loads(line))
        self.messages.put(None)

    def write(self, text):
        self.process.stdin.write(text + "\n")
        self.process.stdin.flush()

    def send(self, method, params=None, notification=False):
        message = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            message["params"] = params
        if not notification:
            self.last_id += 1
            message["id"] = self.last_id
        self.write(json.dumps(message))
        return self.last_id

    def receive(self, timeout=120):
        return self.messages.get(timeout=timeout)

    def request(self, method, params=None):
        ident = self.send(method, params)
        reply = self.receive()
        assert reply["id"] == ident, reply
        return reply

    def start(self):
        result = self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                             "clientInfo": {"name": "test", "version": "1"}})["result"]
        self.send("notifications/initialized", notification=True)
        return result

    def call(self, tool, **arguments):
        """(whether it worked, its text, its images)"""
        result = self.request("tools/call", {"name": tool, "arguments": arguments})["result"]
        text = "\n".join(c["text"] for c in result["content"] if c["type"] == "text")
        return not result["isError"], text, [c for c in result["content"] if c["type"] == "image"]

    def close(self, timeout=20):
        self.process.stdin.close()
        return self.process.wait(timeout)
