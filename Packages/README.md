# Packages

The shared parts of Jarvis. Each folder is a Swift package.

| Package | What it does | Written for |
|---|---|---|
| `KitVoice` | Wake word, echo guard, voice session rules. No audio | macOS, Linux |
| `KitAdvice` | Rules for advice, consent, crisis and health checks | macOS, Linux |
| `KitSources` | Reads calendar files and Markdown notes | macOS, Linux |
| `KitProactive` | Daily digest, quiet hours | macOS, Linux |
| `KitRituals` | Evening review, dates, decisions | macOS, Linux |
| `ConsoleCore` | One turn of talk, spoken approvals | macOS, Linux |
| `jarvis-kit` | Database, link between apps, model client | macOS |
| `vitalis-mac` | The Vitalis health log app and its safety rules | macOS |

Some of the rules began as Python code. That is why comments mention how Python behaves.
