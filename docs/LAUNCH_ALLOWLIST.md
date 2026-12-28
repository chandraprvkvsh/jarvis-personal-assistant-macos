# What Jarvis may open: `launch.json`

Jarvis opens nothing on this Mac until you list it. The list is a file you write by hand. Jarvis reads it and never creates or changes it.

1. Create `launch.json` in the data folder of Jarvis: `~/Library/Application Support/JarvisReminder/launch.json`
2. Make it yours alone: `chmod 600` on that file. A list other accounts can open counts for nothing.
3. Ask "Jarvis, what can you open?" It reads the list, or shows what is wrong with the file.

A change counts at once, without a restart.

```json
{
  "entries": [
    { "say": ["calendar"], "app": "com.apple.iCal" },
    { "say": ["team board", "the board"], "link": "https://example.com/board" },
    { "say": ["evening lights"], "shortcut": "Evening Lights" },
    { "say": ["desk lamp"], "shortcut": "Desk Lamp", "safe": true }
  ]
}
```

| Field | Meaning |
|---|---|
| `say` | One to five spoken names, letters and digits. Each may appear once in the file. |
| `app` | The bundle id. `osascript -e 'id of app "Calendar"'` prints it. |
| `link` | `https://`, or `http://` to this Mac only. No user name or password in it. |
| `shortcut` | The exact name in the Shortcuts app. |
| `safe` | For a Shortcut only: `true` runs it without a question. |

Each entry has `say` and exactly one of `app`, `link` and `shortcut`.

## What you can say
"Open calendar" or "launch calendar"; "run evening lights". Only the listed name counts. "Open calendars" opens nothing.

## Rules
- A Shortcut asks "Shall I?" first, unless you marked it `safe`. Mark only those whose effect you would not mind happening by mistake.
- One mistake in the file and nothing in it counts.
- Nothing opens while the screen is locked (by voice also when Jarvis cannot tell), after "lock down", or from words that are not yours.
- Spoken words are only compared with the names. They are never passed on to an app, a link or a Shortcut, and there is no shell.
- What a Shortcut prints is thrown away. After thirty seconds it is stopped.
- "Undo" cannot take back what an app or a Shortcut did, and says so.
