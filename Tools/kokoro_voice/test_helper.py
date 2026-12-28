"""python3 -B -m unittest discover -s Tools/kokoro_voice    (no model, no sound)"""
import io
import json
import os
import types
import unittest
from pathlib import Path
from unittest import mock

import kokoro_helper as k


class Serve(unittest.TestCase):
    def run_lines(self, *lines, render=lambda t, v, s: (b"\0\0" * 4, 24000)):
        sent = []
        k.serve(io.BytesIO(b"".join(lines)), lambda h, b=b"": sent.append((h, b)), render)
        return sent

    def req(self, **kw):
        return json.dumps({"id": 1, "text": "Hello.", "voice": "af_heart", **kw}).encode() + b"\n"

    def test_a_good_request(self):
        self.assertEqual(self.run_lines(self.req()), [({"id": 1, "ok": True, "rate": 24000, "bytes": 8}, b"\0" * 8)])

    def test_bad_requests_are_refused_and_the_next_one_works(self):
        bad = [b"nonsense\n", b"[]\n", self.req(text=" "), self.req(text="a" * 1001), self.req(voice="am_adam"), self.req(speed=9),
               self.req(speed=True), self.req(id="1"), b"x" * 20000 + b"\n", b"[" * 8000 + b"\n"]
        got = self.run_lines(*bad, self.req(id=7))
        self.assertEqual([h["ok"] for h, _ in got], [False] * len(bad) + [True])
        self.assertEqual(got[-1][0]["id"], 7)

    def test_a_failure_names_no_text(self):
        def render(*_):
            raise RuntimeError("secret words")
        self.assertEqual(self.run_lines(self.req(), render=render), [({"id": 1, "ok": False, "error": "render_failed"}, b"")])

    def test_usage_data_is_off_before_anything_is_loaded(self):
        done = []

        class Runtime(types.ModuleType):
            def __getattr__(self, name):
                if name == "disable_telemetry_events":
                    return lambda: done.append(os.environ.get("ORT_DISABLE_TELEMETRY"))
                done.append(name)
                raise RuntimeError(name)

        fakes = {"numpy": types.ModuleType("numpy"), "onnxruntime": Runtime("onnxruntime"), "kokoro_onnx": types.ModuleType("kokoro_onnx")}
        fakes["kokoro_onnx"].Kokoro = None
        with mock.patch.dict("sys.modules", fakes), mock.patch.dict("os.environ"), mock.patch.object(k, "verify"):
            os.environ.pop("ORT_DISABLE_TELEMETRY", None)
            with self.assertRaises(RuntimeError):
                k.load(Path("/nowhere"), 1)
        self.assertEqual(done, ["1", "SessionOptions"])


if __name__ == "__main__":
    unittest.main()
