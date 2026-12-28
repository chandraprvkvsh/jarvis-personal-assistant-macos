"""Offline, made-up data. Run: cd Tools/wellbeing_bridge && python3 -m unittest test_bridge

A stand-in answers as Project Wellbeing; the requests are signed the way Sources/JarvisServices/DoorProof.swift signs them."""
import hashlib
import hmac
import io
import json
import secrets
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

import bridge

KEY = "5a" * 32


class Upstream:
    def __init__(self):
        self.seen = []

    def open(self, request, timeout):
        self.seen.append((request.get_method(), request.full_url, request.data))
        reply = io.BytesIO(b'data: {"type":"done"}\n' if request.full_url.endswith("/api/chat") else b'{"status":"ok"}')
        reply.status = 200
        return reply


def mac(*parts):
    return hmac.new(KEY.encode(), "\n".join(("jarvis-door-1", *parts)).encode(), hashlib.sha256).hexdigest()


class SlowNonce(str):
    """Makes every look-up slow, so that two requests are between the check and the note at the same time."""

    def __hash__(self):
        time.sleep(0.05)
        return super().__hash__()


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.door = bridge.Bridge(0, KEY, "http://127.0.0.1:3000", "http://127.0.0.1:11434/v1")
        self.door.opener = self.upstream = Upstream()
        threading.Thread(target=self.door.serve_forever, daemon=True).start()
        self.addCleanup(self.door.server_close)
        self.addCleanup(self.door.shutdown)
        self.url, self.port = f"http://127.0.0.1:{self.door.server_port}", str(self.door.server_port)

    def send(self, request):
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=5) as r:
            return r.read()

    def signed(self, method, path, body=b""):
        mine = secrets.token_hex(32)
        a = json.loads(self.send(f"{self.url}/api/challenge?nonce={mine}"))
        self.assertEqual(a["proof"], mac("server", "project-wellbeing-jarvis", self.port, mine, a["nonce"]))
        digest = hashlib.sha256(body).hexdigest()
        proof = mac("client", "project-wellbeing-jarvis", self.port, a["nonce"], method, path, digest)
        return urllib.request.Request(self.url + path, data=body or None, method=method,
                                      headers={"X-Jarvis-Nonce": a["nonce"], "X-Jarvis-Body": digest, "X-Jarvis-Proof": proof})

    def refused(self, request, code):
        with self.assertRaises(urllib.error.HTTPError) as e:
            self.send(request)
        self.assertEqual(e.exception.code, code)

    def test_health_names_the_app_and_the_model(self):
        got = json.loads(self.send(self.signed("GET", "/api/health")))
        self.assertEqual(got, {"status": "ok", "app": "project-wellbeing-jarvis", "modelOrigin": "http://127.0.0.1:11434/v1"})

    def test_a_question_reaches_wellbeing_in_a_form_it_accepts(self):
        asked = {"message": "made-up question", "overrides": {"webSearch": True, "rag": True, "personalContext": False, "spoken": True}}
        self.assertIn(b'"done"', self.send(self.signed("POST", "/api/chat", json.dumps(asked).encode())))
        sent = json.loads(self.upstream.seen[-1][2])
        self.assertEqual(sent["overrides"], {"webSearch": False, "rag": False, "personalContext": False})

    def test_nothing_passes_without_a_proof_or_off_the_list(self):
        self.refused(urllib.request.Request(self.url + "/api/context"), 403)
        once = self.signed("GET", "/api/context")
        self.send(once)
        self.refused(once, 403)  # a nonce works once
        self.refused(self.signed("GET", "/api/export"), 404)
        self.assertEqual(len(self.upstream.seen), 1)

    def test_a_nonce_sent_twice_at_once_works_once(self):
        headers = dict(self.signed("GET", "/api/context").header_items())
        sent = {k.lower(): v for k, v in headers.items()}
        asked = {f"X-Jarvis-{h}": sent[f"x-jarvis-{h.lower()}"] for h in ("Nonce", "Body", "Proof")}
        asked["X-Jarvis-Nonce"] = SlowNonce(asked["X-Jarvis-Nonce"])
        got = []
        threads = [threading.Thread(target=lambda: got.append(self.door.signed("GET", "/api/context", asked, b""))) for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        self.assertEqual(sorted(got), [False, True])

    def test_the_token_is_made_once_and_stays_private(self):
        path = Path(tempfile.mkdtemp()) / "jarvis.token"
        self.assertEqual(bridge.token(path), bridge.token(path))
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        path.chmod(0o644)
        self.assertRaises(SystemExit, bridge.token, path)


if __name__ == "__main__":
    unittest.main()
