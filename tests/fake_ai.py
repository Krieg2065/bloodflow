"""A stand-in for the AI providers on this computer, for tests: python3 tests/fake_ai.py PORT

It answers in each provider's format, and misbehaves on request: the model name chooses how.
  slow, big, cut, refuse, redirect, http500, wrong-key. Anything else gets the text back in capitals.
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FAKE_KEY = "fake-key-for-tests"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, headers=()):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path == "/go":
            return self.reply(302, {}, [("Location", "/there")])
        self.reply(200, {"path": self.path, "cookie": self.headers.get("Cookie", "")}, [("Set-Cookie", "a=b")])

    def do_POST(self):
        asked = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        model, text = asked["model"], asked["messages"][-1]["content"]
        if self.path != "/api/chat" and self.headers.get("Authorization") != "Bearer " + FAKE_KEY or model == "wrong-key":
            return self.reply(401, {"error": {"message": "Incorrect API key: " + self.headers.get("Authorization", "")}})
        if model == "slow":
            time.sleep(5)
        if model == "big":
            return self.reply(200, b"x" * 6_000_000)
        if model == "refuse":
            return self.reply(400, {"error": {"message": "max_tokens is too large for this model"}})
        if model == "redirect":
            return self.reply(307, {}, [("Location", "/elsewhere")])
        if model == "http500":
            return self.reply(500, b"<html>oops</html>")
        out = text.upper()
        if self.path == "/v1/messages":
            stop = "max_tokens" if model == "cut" else "end_turn"
            return self.reply(200, {"content": [{"type": "thinking", "thinking": "…"}, {"type": "text", "text": out}], "stop_reason": stop})
        if self.path == "/api/chat":
            return self.reply(200, {"message": {"role": "assistant", "content": out}, "done": True, "done_reason": "stop"})
        if self.path == "/v1/chat/completions":
            stop = "length" if model == "cut" else "stop"
            return self.reply(200, {"choices": [{"message": {"content": out}, "finish_reason": stop}]})
        self.reply(404, {"error": {"message": "not here"}})


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
