#!/usr/bin/env python3
"""The connection between Jarvis and Project Wellbeing, on 127.0.0.1 only. Standard library only.

usage: python3 Tools/wellbeing_bridge/bridge.py [--model-url URL] [--wellbeing-port 3000]

Jarvis talks to this program on port 8770; it passes a short list of requests on to Project Wellbeing on this computer.
Everything but the challenge needs a request signed with the random token in ~/.config/project-wellbeing-jarvis/jarvis.token
(owner-only, made on the first start). The token itself is never sent. The other side is Sources/JarvisServices/DoorProof.swift;
change both together.

--model-url is the address of the model that Project Wellbeing is set up with. Give it only if it is the same one: Jarvis lets
Wellbeing show its stored data to that model only when your advice settings allow that host. Without it, stored data is not used.
Web search and the document library are always switched off for questions from Jarvis.
"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
import secrets
import stat
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

PORT = 8770
APP, VERSION = "project-wellbeing-jarvis", "jarvis-door-1"
TOKEN = Path.home() / ".config/project-wellbeing-jarvis/jarvis.token"
NONCE_SECONDS, MAX_BODY, TIMEOUT = 30, 64 * 1024, 180

# What Jarvis asks for, and nothing else.
ALLOWED = (
    ("GET", r"/api/(health|context)"),
    ("GET", r"/api/(memories|conversations)\?[A-Za-z0-9=&_-]{1,100}"),
    ("POST", r"/api/(chat|memories)"),
    ("DELETE", r"/api/memories/[0-9a-f-]{36}"),
)


def token(path: Path = TOKEN) -> str:
    """The secret Jarvis and this program prove to each other. Made once; only from a file nobody else can use."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        pass
    else:
        with os.fdopen(fd, "w", encoding="ascii") as f:
            f.write(secrets.token_hex(32) + "\n")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, encoding="ascii") as f:
        info = os.fstat(f.fileno())
        value = f.read(200).strip()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077 or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise SystemExit(f"{path} is damaged or can be used by others. Delete it and start again.")
    return value


def chat_body(raw: bytes) -> bytes:
    """Jarvis's question in the form Project Wellbeing accepts: it refuses unknown fields. A question from Jarvis never
    goes to a search engine or the document library, whatever the request says."""
    body = json.loads(raw)
    asked = body.get("overrides") or {}
    body["overrides"] = {"webSearch": False, "rag": False, "personalContext": asked.get("personalContext") is True}
    return json.dumps(body).encode()


class Bridge(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port: int, key: str, upstream: str, model_url: str = "") -> None:
        super().__init__(("127.0.0.1", port), Handler)
        self.key, self.upstream, self.model_url = key.encode(), upstream, model_url
        self.boot, self.used = secrets.token_bytes(32), {}
        self.lock = threading.Lock()  # one thread per request: check and note a nonce in one step
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def mac(self, key: bytes, *parts: str) -> str:
        return hmac.new(key, "\n".join((VERSION, *parts)).encode(), hashlib.sha256).hexdigest()

    def answer(self, mine: str) -> dict[str, str]:
        head = f"{int(time.time()) + NONCE_SECONDS}.{secrets.token_hex(16)}"
        nonce = f"{head}.{self.mac(self.boot, 'nonce', head)}"
        return {"nonce": nonce, "proof": self.mac(self.key, "server", APP, str(self.server_port), mine, nonce)}

    def signed(self, method: str, path: str, headers, body: bytes) -> bool:
        nonce, digest, proof = (headers.get(f"X-Jarvis-{h}", "") for h in ("Nonce", "Body", "Proof"))
        head, _, seal = nonce.rpartition(".")
        if not hmac.compare_digest(seal.encode(), self.mac(self.boot, "nonce", head).encode()):
            return False
        now, until = time.time(), int(head.split(".")[0])
        good = self.mac(self.key, "client", APP, str(self.server_port), nonce, method, path, digest)
        if until <= now or not hmac.compare_digest(proof.encode(), good.encode()):
            return False
        with self.lock:
            self.used = {n: t for n, t in self.used.items() if t > now}
            if nonce in self.used:
                return False
            self.used[nonce] = until
        return hmac.compare_digest(digest.encode(), hashlib.sha256(body).hexdigest().encode())


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: object) -> None:
        return None


class Handler(BaseHTTPRequestHandler):
    server: Bridge
    timeout = TIMEOUT

    def log_message(self, *args: object) -> None:
        pass  # requests hold personal words

    def reply(self, code: int, data: bytes = b"", kind: str = "application/json") -> None:
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_one(self) -> None:
        method, path = self.command, self.path
        challenge = re.fullmatch(r"/api/challenge\?nonce=([0-9a-f]{64})", path)
        if method == "GET" and challenge:
            return self.reply(200, json.dumps(self.server.answer(challenge[1])).encode())
        length = self.headers.get("Content-Length", "0")
        if not length.isdigit() or int(length) > MAX_BODY:
            return self.reply(413)
        body = self.rfile.read(int(length))
        # A web page that reaches this port has no token, so it gets no further than here.
        if urlsplit("//" + self.headers.get("Host", "")).hostname != "127.0.0.1" or not self.server.signed(method, path, self.headers, body):
            return self.reply(403)
        if not any(method == m and re.fullmatch(p, path) for m, p in ALLOWED):
            return self.reply(404)
        try:
            if path == "/api/chat":
                body = chat_body(body)
            request = urllib.request.Request(self.server.upstream + path, data=body or None, method=method)
            if body:
                request.add_header("Content-Type", "application/json")
            with self.server.opener.open(request, timeout=TIMEOUT) as answer:
                if path == "/api/chat":
                    return self.stream(answer)
                data = answer.read()
                if path == "/api/health":
                    data = json.dumps({"status": json.loads(data).get("status"), "app": APP, "modelOrigin": self.server.model_url}).encode()
                return self.reply(answer.status, data)
        except urllib.error.HTTPError as e:
            return self.reply(e.code if e.code >= 400 else 502)
        except (OSError, ValueError, AttributeError):
            return self.reply(502)

    def stream(self, answer) -> None:
        """Server-sent events, line by line as they come. The end of the connection ends the body."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            for line in iter(answer.readline, b""):
                self.wfile.write(line)
                self.wfile.flush()
        except OSError:
            pass  # Jarvis hung up; closing the upstream connection stops the answer there too

    do_GET = do_POST = do_DELETE = handle_one


def main() -> None:
    args = argparse.ArgumentParser(description="Connect Jarvis to Project Wellbeing on this computer.")
    args.add_argument("--wellbeing-port", type=int, default=3000)
    args.add_argument("--model-url", default="", help="the model address Project Wellbeing uses")
    a = args.parse_args()
    server = Bridge(PORT, token(), f"http://127.0.0.1:{a.wellbeing_port}", a.model_url)
    print(f"Jarvis can now reach Project Wellbeing (127.0.0.1:{PORT}). Stop with Ctrl+C.", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
