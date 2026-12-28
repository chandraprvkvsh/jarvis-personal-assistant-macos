"""Speaks one sentence at a time for Jarvis: a child process on stdin and stdout. No port, no audio files, text never logged.

Runs with the user's own Python environment (kokoro-onnx, onnxruntime), which lives outside this repository: its phonemizer and
espeak-ng are GPL-3.0 and are not shipped here. See README.md.

Request:  {"id": 1, "text": "...", "voice": "af_heart", "speed": 1.0}      one JSON object per line, 8 KB at most
Reply:    {"id": 1, "ok": true, "rate": 24000, "bytes": N} and then N bytes of mono 16-bit PCM
          {"id": 1, "ok": false, "error": "bad_request" | "render_failed"}
The first line is {"ready": true}. The end of stdin ends the program.
"""
import argparse
import hashlib
import json
import os
import sys
from pathlib import Path

VOICES = ("af_heart", "af_bella")
MAX_LINE, MAX_CHARS = 8192, 1000
MODEL, PACK = "kokoro-v1.0.int8.onnx", "voices-v1.0.bin"
SHA256 = {
    MODEL: "6e742170d309016e5891a994e1ce1559c702a2ccd0075e67ef7157974f6406cb",
    PACK: "bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d",
}


def verify(path, want):
    with open(path, "rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != want:
            raise SystemExit(f"hash mismatch: {path.name}")


def parse(line):
    """The checked request, or ValueError."""
    if len(line) > MAX_LINE:
        raise ValueError("too long")
    req = json.loads(line)
    if not isinstance(req, dict):
        raise ValueError("not an object")
    rid, text, voice, speed = req.get("id"), req.get("text"), req.get("voice"), req.get("speed", 1.0)
    if type(rid) is not int or not isinstance(text, str) or not text.strip() or len(text) > MAX_CHARS:
        raise ValueError("text")
    if voice not in VOICES or type(speed) not in (int, float) or not 0.5 <= speed <= 2.0:
        raise ValueError("voice")
    return rid, text.strip(), voice, float(speed)


def serve(stdin, send, render):
    """`render(text, voice, speed)` gives PCM bytes and the rate."""
    while line := stdin.readline(MAX_LINE + 1):
        rid = None
        try:
            if len(line) > MAX_LINE:
                while line and not line.endswith(b"\n"):
                    line = stdin.readline(MAX_LINE)
                raise ValueError("too long")
            rid, text, voice, speed = parse(line)
        except (ValueError, RecursionError):
            send({"id": rid, "ok": False, "error": "bad_request"})
            continue
        try:
            body, rate = render(text, voice, speed)
        except Exception as e:  # the type only: a message may hold the text
            print(f"render failed: {type(e).__name__}", file=sys.stderr)
            send({"id": rid, "ok": False, "error": "render_failed"})
            continue
        send({"id": rid, "ok": True, "rate": rate, "bytes": len(body)}, body)


def load(models, threads):
    # onnxruntime has a sender of usage data built in. Off before it is loaded, and off again through its own switch. (There is no network either.)
    os.environ["ORT_DISABLE_TELEMETRY"] = "1"
    import numpy as np
    import onnxruntime as rt

    rt.disable_telemetry_events()
    from kokoro_onnx import Kokoro

    for name, want in SHA256.items():
        verify(models / name, want)
    options = rt.SessionOptions()
    options.intra_op_num_threads = threads
    session = rt.InferenceSession(str(models / MODEL), options, providers=["CPUExecutionProvider"])
    tts = Kokoro.from_session(session, str(models / PACK))

    def render(text, voice, speed):
        audio, rate = tts.create(text, voice=voice, speed=speed, lang="en-us")
        return (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes(), rate

    return render


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", type=Path, required=True)
    ap.add_argument("--threads", type=int, default=4)
    args = ap.parse_args()

    # The protocol owns the real stdout; whatever a library prints goes to stderr.
    out = os.fdopen(os.dup(1), "wb")
    os.dup2(2, 1)

    def send(header, body=b""):
        out.write(json.dumps(header).encode() + b"\n" + body)
        out.flush()

    render = load(args.models, args.threads)
    render("I am ready when you are.", VOICES[0], 1.0)  # the first render is slow
    send({"ready": True})
    try:
        serve(sys.stdin.buffer, send, render)
    except BrokenPipeError:
        os._exit(0)


if __name__ == "__main__":
    main()
