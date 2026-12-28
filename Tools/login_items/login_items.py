#!/usr/bin/env python3
"""Open Docker Desktop and Vitalis in the background at login. usage: login_items.py install | uninstall | status

Docker brings back containers that are set to restart by themselves. Vitalis keeps the health log and
answers Jarvis on its socket. Each gets one LaunchAgent that opens the app once, without taking the focus; an app you quit stays closed
until the next login. uninstall removes both files and closes nothing.
"""
from __future__ import annotations

import os
import plistlib
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
AGENTS = HOME / "Library/LaunchAgents"
APPS = {"dev.local.open-docker": Path("/Applications/Docker.app"), "dev.local.open-vitalis": HOME / "Applications/Vitalis.app"}


def agent(label: str, app: Path) -> dict[str, object]:
    # -g: behind the other windows; -j: hidden
    return {"Label": label, "ProgramArguments": ["/usr/bin/open", "-g", "-j", str(app)], "RunAtLoad": True, "ProcessType": "Background"}


def ctl(*args: str) -> int:
    return subprocess.run(["launchctl", *args], capture_output=True).returncode


def main(argv: list[str]) -> int:
    domain = f"gui/{os.getuid()}"
    if argv not in (["install"], ["uninstall"], ["status"]):
        print(__doc__)
        return 2
    for label, app in APPS.items():
        file = AGENTS / f"{label}.plist"
        if argv == ["install"]:
            if not app.exists():
                print(f"{app.stem}: not installed, skipped")
                continue
            AGENTS.mkdir(parents=True, exist_ok=True)
            file.write_bytes(plistlib.dumps(agent(label, app)))
            ctl("bootout", f"{domain}/{label}")
            print(f"{app.stem}:", "opens at login" if ctl("bootstrap", domain, str(file)) == 0 else "launchd did not take it")
        elif argv == ["uninstall"]:
            ctl("bootout", f"{domain}/{label}")
            file.unlink(missing_ok=True)
            print(f"{app.stem}: no longer opens at login")
        else:
            print(f"{app.stem}:", "opens at login" if file.exists() and ctl("print", f"{domain}/{label}") == 0 else "not set")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
