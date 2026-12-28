<div align="center">

# Jarvis for macOS

**A personal assistant in your Mac's menu bar, with your own AI model.**

![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

</div>

You talk or type. It remembers, reminds you, and keeps asking until the thing is done.

You bring **your own** AI model, running on your Mac or your home network. Jarvis refuses cloud models.

## Contents

- [Features](#features) · [Requirements](#requirements) · [Build and install](#build-and-install)
- [Bring your own model](#bring-your-own-model) · [Connect the other apps](#connect-the-other-apps) · [Other ways to use it](#other-ways-to-use-it)
- [Folder map](#folder-map) · [Privacy](#privacy) · [Security](#security) · [Tests](#tests) · [Contributing](#contributing) · [Licence](#licence)

## Example

```
you:     remind me to send the invoice at 5 and the board deck by Friday
Jarvis:  Send the invoice, today at 5 PM. Filed.
         Send the board deck, Friday at 5 PM. Done.
   ... 5:00 pm ...
Jarvis:  A gentle reminder: "Send the invoice".
you:     I sent the invoice
Jarvis:  Send the invoice is done.
```

(Shortened. The exact words differ.)

## Features

- **Reminders in plain language.** Several in one sentence. "In two hours", "every Monday at 9".
- **Reminders that do not give up.** They repeat, and the tone gets sharper. "Be nice to me" softens it. Quiet hours are 22:00 to 08:00.
- **Tick off by saying so.** "I sent the invoice." If two reminders match, it asks which one.
- **Memory.** "Remember that my gym bag is in the car."
- **Notes, expenses, decisions, contacts and deals**, in local files.
- **A plan for the day.** "What should I do today?"
- **Works without a model.** Simple rules handle the common sentences.
- **Safety cards.** Emergency and crisis wording shows a fixed card first.
- **Optional parts** you can add (neural voice, web search, a life log): [docs/OPTIONAL_PARTS.md](docs/OPTIONAL_PARTS.md).

Jarvis is **not** a medical, legal, financial or crisis service. Its word lists miss things. In an emergency, phone first.

It speaks English and understands some Hinglish (Hindi in Latin letters). The helpline region is a setting (see [Using the suite](docs/USING_SUITE.md)),
but the main crisis card always shows India and US numbers. Product research knows the shops of some countries only.

## Requirements

- a Mac with Apple silicon and macOS 14 or later (hands-free "Jarvis, ..." needs macOS 26 or later)
- Apple's Command Line Tools with Swift 6; Xcode is not needed
- optional: a model server, see [Bring your own model](#bring-your-own-model)

## Build and install

**1. Install Apple's tools.** Open Terminal and run:

```sh
xcode-select --install
swift --version        # should say 6.0 or later
```

**2. Get the code.** Everything it builds with is in this repository.

```sh
mkdir -p ~/jarvis-suite && cd ~/jarvis-suite
git clone https://github.com/chandraprvkvsh/jarvis-personal-assistant-macos.git
cd jarvis-personal-assistant-macos
```

**3. Try it in the terminal.** This needs no model and no permissions, and saves nothing.

```sh
swift run jarvisctl utter "remind me to call the bank tomorrow at 9" --dry-run --offline
```

**4. Connect your model.** See the next section. You can also do this later.

**5. Build and install the app.**

```sh
scripts/build_app.sh --install
open ~/Applications/Jarvis.app
```

**6. Allow what it needs.** Click the **J** in the menu bar, choose **Set up permissions**, and allow Speech Recognition, Microphone and Notifications.

**7. Talk to it.** Hold **Control + Option + J**, speak, let go.

`scripts/status.sh` says what is installed, running and connected. It never prints your key.

macOS asks for the permissions again after each build? That is normal without a certificate. [docs/SIGNING.md](docs/SIGNING.md) shows how to stop it.

**Remove it:** quit Jarvis and delete `~/Applications/Jarvis.app`. Your data is in `~/Library/Application Support/JarvisReminder`. Backups made by the
install script are in `~/jarvis-suite/backups.noindex`. Delete those too if you want the data gone.

## Bring your own model

There is no built-in model. Any server with the OpenAI chat API should work if it supports `/chat/completions`, streaming, JSON output and tool calls.
Ollama, LM Studio, llama.cpp and vLLM offer this API. Not every model is good at tool calls.

**1. Make a settings file** that only you can read:

```sh
mkdir -p ~/.config/local-llm
touch ~/.config/local-llm/local-llm.env
chmod 600 ~/.config/local-llm/local-llm.env
open -e ~/.config/local-llm/local-llm.env
```

**2. Put these three lines in it.** All three need a value.

```sh
LOCAL_LLM_BASE_URL=http://127.0.0.1:11434/v1
LOCAL_LLM_API_KEY=none
LOCAL_LLM_MODEL=your-model-name
```

- This address is the usual one for Ollama. LM Studio normally uses port 1234.
- No key on your server? Write any word, such as `none`.
- Optional: `LOCAL_LLM_THINK_MODEL` names a second model on the same server for hard questions.

**3. Restart Jarvis** and run `scripts/status.sh`.

**The address must be on this Mac or your private network:** `localhost`, an address such as `10.1.2.3`, or a `.local` name. Jarvis refuses anything
else and uses its rules only.

> **Using Vitalis?** It reads the same file, and your health notes go to the model address named there. Keep that address on your Mac or your
> private network.

## Connect the other apps

Jarvis works alone. Connect the apps you want.

| App | Why connect it | Port |
|---|---|---|
| **Vitalis** (Mac app in this repository; health log, not medical advice) | say what you ate or how you slept, then confirm it | none |
| **[Momentum](https://github.com/chandraprvkvsh/momentum)** (productivity) | goals, projects, habits and work advice | 8775 |
| **[Project Wellbeing](https://github.com/chandraprvkvsh/project-wellbeing)** (wellbeing advisor, not professional advice) | advice on life and relationships, from what you told it | 3000, through 8770 |

### Vitalis

```sh
Packages/vitalis-mac/scripts/build_app.sh --install
open ~/Applications/Vitalis.app
```

Check: tell Jarvis "I slept six hours". Vitalis shows what it understood, and saves it when you press OK there.

Jarvis uses this Mac app. The Python [vitalis](https://github.com/chandraprvkvsh/vitalis) is a separate health logbook,
which connects to [Jarvis for Linux](https://github.com/chandraprvkvsh/jarvis-personal-assistant-linux).

### Momentum

You need Python 3.11 or later, `git`, and a [model](#bring-your-own-model). Put Momentum next to this folder:

```sh
cd ~/jarvis-suite
git clone https://github.com/chandraprvkvsh/momentum.git
cd jarvis-personal-assistant-macos
python3 Tools/momentum_bridge/service.py install
python3 Tools/momentum_bridge/service.py status
```

The last command should print `proved and running`. Try "tell Momentum my goal is to finish the course by 31 March".

- It starts at login and listens on this Mac only (`127.0.0.1:8775`).
- `service.py stop` stops it. `service.py uninstall` removes it. Your data stays in `~/.local/share/momentum`.
- It installs the Momentum version this link was written for. Give the model address as a number or `localhost`.

### Project Wellbeing

You need Docker. Start Project Wellbeing under the name Jarvis looks for, after setting `.env` as its README says:

```sh
cd ~/jarvis-suite
git clone https://github.com/chandraprvkvsh/project-wellbeing.git
cd project-wellbeing
cp .env.example .env      # set PW_DB_PASSWORD and your model
docker compose -p project-wellbeing-jarvis up -d --build
```

Then, in a second Terminal window, start the connection and leave it running:

```sh
cd ~/jarvis-suite/jarvis-personal-assistant-macos
python3 Tools/wellbeing_bridge/bridge.py
```

Check: ask Jarvis "is Wellbeing running", then "ask Wellbeing how to compare two job offers".

- The connection listens on this Mac only (`127.0.0.1:8770`), and both sides prove a shared secret before your words are sent.
- Your question goes to the model Project Wellbeing is set up with. Jarvis's questions never go to web search.

**Letting answers use your stored data (optional).** This works when both apps use the same model server and it runs
on this Mac. Ollama is shown.

1. Jarvis (`~/.config/local-llm/local-llm.env`): `LOCAL_LLM_BASE_URL=http://127.0.0.1:11434/v1`.
2. Project Wellbeing (`.env`): `AI_PROVIDER=ollama`, `OLLAMA_BASE_URL=http://host.docker.internal:11434` and
   `OLLAMA_MODEL`. Inside Docker, `host.docker.internal` is the name for this Mac. For another OpenAI-compatible server,
   such as LM Studio, use `AI_PROVIDER=remote`, `REMOTE_BASE_URL=http://host.docker.internal:1234/v1`, `REMOTE_MODEL` and
   `REMOTE_API_KEY` (any word if the server has no key), and port 1234 in step 1 too. After a change, run the
   `docker compose` command again.
3. Stop the bridge (Ctrl+C) and start it with the address **as Jarvis has it**, not as Wellbeing has it:

   ```sh
   python3 Tools/wellbeing_bridge/bridge.py --model-url http://127.0.0.1:11434/v1
   ```

   The scheme, host and port must match step 1 exactly: `localhost` and `127.0.0.1` count as different.
4. In **Advice setup**, general, health and relationship details must all be allowed. For a model on this Mac they are
   allowed until you save another choice.

A model on another computer is not supported here: Project Wellbeing accepts plain `http` only for a model on this
computer, and an HTTPS setup to a private-network address has not been tested. If Wellbeing uses a different or a hosted
model, leave `--model-url` out; stored data is then not used.

### Good to know

- When Jarvis starts, it also starts Momentum, Vitalis and the Wellbeing containers. Its menu shows which ones are running.
- To cut every link, say "lock down".

What to say to each app: [docs/USING_SUITE.md](docs/USING_SUITE.md).

Computer use is a sibling project you run on its own:
[jarvis-computer-use-agent](https://github.com/chandraprvkvsh/jarvis-computer-use-agent).

## Other ways to use it

| Way | Command |
|---|---|
| Terminal chat | `swift run jarvisctl chat` |
| Web page on this Mac | `swift run jarvisd`, then open the address it prints |

They share the app's reminders and memory.

## Folder map

| Folder | What is in it |
|---|---|
| `Sources/JarvisApp` | The menu bar app |
| `Sources/JarvisCore` | Times, reminders, matching. Plain rules |
| `Sources/JarvisGuard` | Emergency and crisis check. Runs first |
| `Sources/JarvisTurn` | What happens to one sentence, from start to end |
| `Sources/JarvisBrain`, `JarvisPlan`, `JarvisLLM`, `JarvisAdvisor` | What the model is asked, and the checks on its answers |
| `Sources/JarvisVoice`, `JarvisSpeech` | Microphone, wake word, speaking |
| `Sources/JarvisServices`, `JarvisSuite` | Links to Momentum, Project Wellbeing and Vitalis |
| `Sources/JarvisStore`, `JarvisCrm`, `JarvisJournal`, `JarvisRituals` | Local databases |
| `Sources/jarvisctl`, `jarvisd` | Terminal tool, local web page |
| `Packages/` | Shared packages and the Vitalis app: [Packages/README.md](Packages/README.md) |
| `Tools/` | Momentum and Wellbeing links, neural voice helper, login items |
| `scripts/` | Build, install, backup, restore, status |
| `Tests/`, `Fixtures/` | Tests and made-up test data |
| `docs/` | Guides. Start with [USING_JARVIS.md](docs/USING_JARVIS.md) |

## Privacy

- No account, no telemetry. The code contacts your model server, the apps you connect, and nothing else by itself.
- Data is in local SQLite files that only your user can read. Turn on FileVault to protect stored data.
- Speech becomes text on the Mac. Audio is not stored. With hands-free on, the microphone listens all the time for the name "Jarvis".
- **What your model sees:** your sentence, titles of open reminders and, for some requests, recent talk or saved items. **Until you choose, a model on
  this Mac or your private network may also see health and relationship subjects.** Change that with `swift run jarvisctl advice setup` or in the
  menu under **Advice setup**.
- Keep backups out of repositories and cloud folders.

## Security

The model suggests; Swift code checks and makes every change. Deleting asks first. The web page listens on `127.0.0.1` only and needs a token.

Report problems privately: [SECURITY.md](SECURITY.md).

## Tests

On a Mac:

```sh
JARVIS_NO_LAUNCH=1 swift test      # the app
scripts/e2e_headless.sh            # whole conversations, no model, no window
```

Most shared packages are written to build on Linux too, for example `cd Packages/KitVoice && swift test`.

## Contributing

Bug reports are welcome. Include your Mac, your macOS version, the output of `swift --version` and what happened. Remove private data first.
Keep each pull request small and add a test. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

[MIT](LICENSE). A few data tables come from Unicode and keep their own licence: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Name

"Jarvis" is only the name of this hobby project. It is not connected to Marvel, Disney or any other company.
