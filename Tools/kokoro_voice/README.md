# The neural voice

`kokoro_helper.py` renders sentences with Kokoro-82M on this Mac. Jarvis starts it as a child process (`Sources/JarvisVoice/KokoroHelper.swift`),
without network access and with a private temporary folder. Nothing is downloaded at run time. Without the folder below, Jarvis uses the system voice.

Expected outside this repository, in `~/.local/share/jarvis/kokoro`:

| Part | Licence |
|---|---|
| `models/kokoro-v1.0.int8.onnx`, `models/voices-v1.0.bin` (hashes are checked at every start) | Apache-2.0 (Kokoro-82M) |
| `venv/`: kokoro-onnx, onnxruntime | MIT |
| `venv/`: phonemizer, espeak-ng (through espeakng-loader) | **GPL-3.0-or-later** |

You install these parts yourself. They are not in this repository and not in the app bundle. If you pass Jarvis on together with the GPL parts, the GPL
applies to what you pass on.

Tests: `python3 -B -m unittest discover -s Tools/kokoro_voice`. The real voice is tested by `NeuralVoiceLiveTests`, which writes files and plays nothing.
