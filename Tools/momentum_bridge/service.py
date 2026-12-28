#!/usr/bin/env python3
"""Momentum as a background service of this user. usage: service.py install | settings | stop | start | status | uninstall

install    creates a private Python environment, installs Momentum from a pinned commit of the checkout next to this repository, writes the
           owner-only model settings, and starts a login item (LaunchAgent) on 127.0.0.1:8775
settings   writes the model settings again (and the access token, if there is none) and restarts (after a change of address, key or model)
stop       stops it and keeps it off, also after the next login; start puts it back
uninstall  stops it and removes the login item; the data in ~/.local/share/momentum stays
Prints names, never values.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import os
import plistlib
import re
import secrets
import shutil
import stat
import subprocess
import sys
import urllib.request
from pathlib import Path

LABEL = "dev.local.momentum-jarvis"
COMMIT = "455a1fc67d688df4bb08b6866465b4031d46d5c6"  # the commit this bridge was written for; it reaches into Momentum's modules, so a new one needs its tests
PORT = 8775
HERE = Path(__file__).resolve().parent
HOME = Path.home()
SOURCE = Path(os.environ.get("MOMENTUM_SOURCE", HERE.parents[2] / "momentum"))
ASSETS = Path(os.environ.get("MOMENTUM_ASSETS", HOME / ".local/share/jarvis/momentum"))
LLM_ENV = Path(os.environ.get("LOCAL_LLM_ENV", HOME / ".config/local-llm/local-llm.env"))
AGENT = HOME / "Library/LaunchAgents" / f"{LABEL}.plist"
OUT_ENV = HOME / ".config/momentum/llm.env"
TOKEN = HOME / ".config/momentum/jarvis.token"
DATA = HOME / ".local/share/momentum"


def read_env(path: Path) -> dict[str, str]:
    if stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise SystemExit("The model settings can be read by others; run chmod 600 on the file first.")
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        m = re.fullmatch(r"\s*(?:export\s+)?([A-Z][A-Z0-9_]*)=(.*)", line)
        if m:
            v = m.group(2).strip()
            out[m.group(1)] = v[1:-1] if len(v) > 1 and v[0] == v[-1] and v[0] in "\"'" else v
    return out


def write_settings(source: Path = LLM_ENV, target: Path = OUT_ENV) -> None:
    llm = read_env(source)
    names = {"LLM_BASE_URL": "LOCAL_LLM_BASE_URL", "LLM_API_KEY": "LOCAL_LLM_API_KEY", "LLM_MODEL": "LOCAL_LLM_MODEL"}
    if missing := [v for v in names.values() if not llm.get(v)]:
        raise SystemExit("Missing in the settings file: " + ", ".join(missing))
    target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = target.with_name(target.name + ".new")
    tmp.unlink(missing_ok=True)
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as f:
        f.write("".join(f"{k}={llm[v]}\n" for k, v in names.items()))
    os.replace(tmp, target)
    print("settings written (owner-only):", ", ".join(names))


def write_token(target: Path = TOKEN) -> None:
    """The secret that Jarvis and the service prove to each other. Kept when there is one; remove the file to change it."""
    target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        if target.is_symlink() or re.fullmatch(r"[0-9a-f]{64}", target.read_text(encoding="ascii", errors="replace").strip()):
            return
        target.unlink()  # empty or cut off (a write that failed): the service would refuse it for ever
        return write_token(target)
    with os.fdopen(fd, "w", encoding="ascii") as f:
        f.write(secrets.token_hex(32) + "\n")
    print("access token written (owner-only)")


def agent() -> dict[str, object]:
    return {
        "Label": LABEL,
        "ProgramArguments": [str(ASSETS / "venv/bin/python"), "-I", str(ASSETS / "bridge.py"), str(PORT)],
        "RunAtLoad": True,
        "KeepAlive": True,
        "ThrottleInterval": 10,
        "ProcessType": "Background",
        "Umask": 0o077,
        "StandardOutPath": str(DATA / "service.log"),
        "StandardErrorPath": str(DATA / "service.log"),
    }


def ctl(*args: str, check: bool = False) -> int:
    return subprocess.run(["launchctl", *args], check=check, capture_output=True).returncode


def domain() -> str:
    return f"gui/{os.getuid()}"


def start() -> None:
    ctl("enable", f"{domain()}/{LABEL}")
    ctl("bootout", f"{domain()}/{LABEL}")
    for _ in range(20):  # bootout returns before the old process is gone
        if ctl("bootstrap", domain(), str(AGENT)) == 0:
            return
        subprocess.run(["sleep", "0.5"], check=True)
    raise SystemExit("launchd did not take the login item.")


def install() -> None:
    commit = subprocess.run(["git", "-C", str(SOURCE), "rev-parse", COMMIT], check=True, capture_output=True, text=True).stdout.strip()
    ASSETS.mkdir(parents=True, exist_ok=True)
    python = ASSETS / "venv/bin/python"
    if not python.exists():
        subprocess.run([shutil.which("python3.13") or sys.executable, "-m", "venv", str(ASSETS / "venv")], check=True)
    # pip clones the commit into its own folder: nothing is written into the public checkout.
    subprocess.run([str(python), "-m", "pip", "install", "-q", "--disable-pip-version-check", f"momentum @ git+file://{SOURCE}@{commit}"], check=True)
    shutil.copyfile(HERE / "bridge.py", ASSETS / "bridge.py")
    write_settings()
    write_token()
    DATA.mkdir(parents=True, exist_ok=True, mode=0o700)
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    AGENT.write_bytes(plistlib.dumps(agent()))
    start()
    print("installed; runs at login on 127.0.0.1:%d" % PORT)


def fetch(path: str, headers: dict[str, str]) -> dict[str, object]:
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", headers={"X-Jarvis": "1", **headers})
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=5) as r:
        return json.loads(r.read(100_000))


def status() -> int:
    """The service proves itself first, as it does to Jarvis (see bridge.py)."""
    try:
        key = TOKEN.read_text(encoding="ascii").strip().encode()
        mac = lambda *parts: hmac.new(key, "\n".join(("jarvis-door-1", *parts)).encode(), hashlib.sha256).hexdigest()  # noqa: E731
        mine, path, empty = secrets.token_hex(32), "/jarvis/v1/health", hashlib.sha256(b"").hexdigest()
        a = fetch("/jarvis/v1/challenge?nonce=" + mine, {})
        nonce = str(a.get("nonce"))
        if not re.fullmatch(r"[0-9a-f.]{16,200}", nonce) or not hmac.compare_digest(str(a.get("proof")).encode(), mac("server", "momentum-jarvis", str(PORT), mine, nonce).encode()):
            print("something else answers on this port")
            return 1
        proof = mac("client", "momentum-jarvis", str(PORT), nonce, "GET", path, empty)
        h = fetch(path, {"X-Jarvis-Nonce": nonce, "X-Jarvis-Body": empty, "X-Jarvis-Proof": proof})
    except (OSError, ValueError):
        print("not running, or it refused")
        return 1
    print("proved and running:", h["app"], h["version"], "| model", "set" if h["model"] else "not set")
    return 0


def main(argv: list[str]) -> int:
    match argv:
        case ["install"]:
            install()
        case ["settings"]:
            write_settings()
            write_token()
            start()
        case ["start"]:
            start()
        case ["stop"]:
            ctl("disable", f"{domain()}/{LABEL}")
            ctl("bootout", f"{domain()}/{LABEL}")
        case ["uninstall"]:
            ctl("bootout", f"{domain()}/{LABEL}")
            AGENT.unlink(missing_ok=True)
        case ["status"]:
            return status()
        case _:
            print(__doc__)
            return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
