# Optional parts

Jarvis works without all of these.

| Part | State |
|---|---|
| Neural voice (Kokoro) | You install it yourself |
| Apps, links and Shortcuts by voice | You write a list: [LAUNCH_ALLOWLIST.md](LAUNCH_ALLOWLIST.md) |
| Web search and research | You supply the program |
| Life log | You supply the program |
| Project Wellbeing | You connect it: see below |

## Neural voice

Without it, Jarvis speaks with the voices of macOS. What to install, where, and the licences: [Tools/kokoro_voice/README.md](../Tools/kokoro_voice/README.md).

## Web search

`Sources/JarvisWeb` starts a separate program, `qh`. If you want to write your own, Jarvis looks for it at `~/.local/share/jarvis/qh/bin/qh`. It must
answer `qh lookup --json` and `qh research --json` in the shape that `Sources/JarvisWeb/Harness.swift` reads.

## Life log

`Sources/JarvisLifelog` starts a separate Python program, `lifelog`, from `~/.local/share/jarvis/lifelog/venv/bin/python`. It is off until you turn it on.

## Project Wellbeing

The client is in `Sources/JarvisServices`, and `Tools/wellbeing_bridge/bridge.py` is the other side. Setup:
[README](../README.md#project-wellbeing).
