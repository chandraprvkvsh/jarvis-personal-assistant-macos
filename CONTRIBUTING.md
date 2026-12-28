# Contributing

Bug reports, tests, documentation and fixes are welcome.

## A good bug report

- Your Mac, your macOS version, and the output of `swift --version`.
- What you said or typed, what you expected, and what happened.
- The output of `scripts/status.sh`. It does not print your key.
- No private data. Change names and details first.

[docs/MANUAL_CHECKLIST.md](docs/MANUAL_CHECKLIST.md) lists what only a person at a Mac can check.

## Before you send a change

```sh
JARVIS_NO_LAUNCH=1 swift test             # the app, on a Mac
(cd Packages/KitVoice && swift test)      # each package you changed
```

- One change per pull request. Keep it small.
- Add a test. For a bug, write the failing test first.
- Use made-up data only. Never commit keys, settings files, logs or recordings.
- Do not weaken a safety check to make a test pass.
- Say what you ran and what you did not.
- Changes are accepted under the MIT licence.
- Security problems: see [SECURITY.md](SECURITY.md).
