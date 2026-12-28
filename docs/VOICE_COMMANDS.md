# What you can say

Generated from `Sources/JarvisCommands/Catalog/Catalog.swift`; a test compares the two. To write it again: `WRITE_DOCS=1 swift test --filter CatalogTests`.

Tiers: R reads, L is small and reversible or only restricts, A asks for a "yes", B is harder to take back, H needs hands. A sentence opened by the wake word reaches R, L and A at most.

## Reminders

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 1 | add, finish or move a reminder; remember a fact | "remind me to call the bank at 5", "move the bank to Friday", "remember that the gate code changed" | A | as before | works |
| 2 | delete or forget something (read back first, then a "yes"; "restore ..." brings it back) | "delete the bank reminder" | A | as before | works |
| 3 | take back the last thing | "undo", "undo that" | L | as before | works |
| 3 | change the last thing | "no, I meant Friday", "not Asha, Anita" | A | as before | works |
| 3 | point at something from the list I just gave | "the second one is done", "move that one to Friday", "delete both" | A | as before | works |
| 4 | log a note, an expense, a decision or a contact | "note that the demo went well", "I spent 400 on lunch" | A | as before | works |
| 7 | read a list aloud; then next, more, the rest | "read the overdue ones", "read today's list", "read my list", "read the done ones" | R | nothing asked | works |
| 7 | say the last answer again | "say that again", "repeat that" | R | nothing asked | works |

## Settings

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 7 | speak slower, faster or normally | "slower", "speak faster", "normal speed" | L | nothing asked | works |
| 10 | show or hide the small panel | "show the panel", "hide the panel" | R | nothing asked | works |
| 11 | answer on screen only | "mute yourself", "stop speaking replies" | L | nothing asked | works |
| 11 | speak replies again | "speak again", "unmute yourself" | L | nothing asked | works |
| 12 | change the voice | "change your voice", "use a different voice" | L | nothing asked | works |
| 13 | quiet hours on or off, gentle mode | "quiet hours off", "be nice to me" | L | as before | works |
| 13 | set the quiet hours | "quiet hours from ten to seven", "set quiet hours from 11 pm to 6 am" | L | nothing asked | works |
| 14 | keep listening on battery | "keep listening on battery" | A | asks, then "yes" | works |
| 14 | stop listening on battery | "save battery", "stop listening on battery" | L | nothing asked | works |
| 15 | answer only when you say hey first | "only answer to hey Jarvis" | L | nothing asked | works |
| 15 | answer to the name alone | "plain Jarvis is fine", "your name is enough" | A | asks, then "yes" | works |
| 16 | change the English you speak | "use Indian English", "use British English" | A | asks, then "yes" | works |
| 17 | stop listening until the hotkey | "stop listening", "pause Jarvis" | L | as before | works |
| 17 | stop listening for a while | "stop listening for an hour", "stop listening until five" | L | as before | works |
| 18 | listen again after stop listening |  | H | hands only | Press the hotkey, or use the menu bar item Hands-free. |
| 19 | download the speech model from Apple | "download the speech model" | A | asks, then "yes" | works |
| 20 | which permissions I have | "check permissions" | R | nothing asked | works |
| 20 | open the settings page of a permission | "open microphone settings", "open notification settings" | L | nothing asked | works |
| 21 | whether I start at login | "do you start at login" | R | nothing asked | works |
| 21 | start me at login | "start at login" | H | hands only | That needs one click: the menu bar item Open at login. |
| 22 | quit | "quit" | A | asks, then "yes" | works |
| 22 | restart me | "restart yourself" | A | asks, then "yes" | works |
| 23 | check that I work | "are you all right", "check yourself" | R | nothing asked | works |
| 23 | check that the model answers | "is the model up" | R | nothing asked | works |
| 26 | what I can do | "what can you do", "help with reminders", "what needs my hands" | R | nothing asked | works |
| 35 | stop talking | "stop" | L | as before | works |

## Safety

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 8 | what I heard last | "what did you hear" | R | nothing asked | works |
| 8 | what the last suggestion was built from (counts) | "what did you use for that" | R | nothing asked | works |
| 10 | show or hide the sheet for what the model may see | "show advice setup", "close advice setup" | R | nothing asked | works |
| 24 | back up my own data | "back up my data" | L | nothing asked | works |
| 25 | restore a backup, install an update | "restore my data", "update yourself" | H | hands only | That is done in the terminal, with the scripts in my project folder. |
| 27 | answer a waiting question | "yes", "no" | A | as before | works |
| 28 | contact no other app and take no spoken approval | "lock down" | L | nothing asked | works |
| 28 | stop talking to Vitalis | "stop talking to Vitalis" | L | nothing asked | works |
| 28 | take no more spoken approvals | "no more spoken approvals" | L | nothing asked | works |
| 29 | lift the lockdown, talk to Vitalis again, allow spoken approvals | "lift the lockdown", "start talking to Vitalis again", "allow spoken approvals" | H | hands only | Only your hands can turn that back on: change it in the file suite.json in my support folder. |
| 30 | what the model may see | "what can the model see" | R | nothing asked | works |
| 31 | take something away from the model | "stop sharing health with the model", "stop sharing everything with the model" | L | nothing asked | works |
| 32 | let the model see more | "let the model see my health" | H | hands only | That has to be typed by hand. Say show advice setup, and I will open the sheet. |
| 33 | answer the safety card |  | R | as before | works |
| 34 | close the safety card | "close the card" | H | hands only | Please close the card with its button, once you have read it. |

## Health

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 36 | pass a health note to Vitalis; you save it there | "I slept six hours", "I took my evening tablets" | A | as before | works |
| 37 | say that something waits in Vitalis, after a health note was passed on |  | R | as before | works |
| 38 | open Vitalis | "open Vitalis" | L | nothing asked | works |
| 39 | how many items wait in Vitalis | "what is waiting in Vitalis" | R | as before | works |
| 40 | change, export or erase health records | "delete my health records", "export my health data" | H | hands only | That is done by hand, in Vitalis. |

## Apps

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 41 | what is running | "is the planner running", "what is running" | R | nothing asked | not yet (planned) |
| 42 | start a service | "start the planner" | L | nothing asked | not yet (planned) |
| 43 | stop a service | "stop the planner" | H | hands only | not yet (planned) |
| 44 | open an app from your list | "open Calendar" | L | nothing asked | for what is in launch.json (LAUNCH_ALLOWLIST.md) |
| 45 | open a link from your list | "open the investor tracker" | L | nothing asked | for what is in launch.json (LAUNCH_ALLOWLIST.md) |
| 46 | run a Shortcut from your list | "run evening lights" | A | asks, then "yes" | for what is in launch.json (LAUNCH_ALLOWLIST.md) |
| 46 | run a Shortcut that you marked as safe | "run desk lamp" | L | nothing asked | for what is in launch.json (LAUNCH_ALLOWLIST.md) |
| 46 | what is on your list | "what can you open", "help with apps" | R | nothing asked | works |

## Day

| Row | Does | Say | Tier | Confirmed by | State |
|---|---|---|---|---|---|
| 5 | the day in brief, the week, the weekly review | "brief me", "how was my week" | R | as before | works |
| 6 | what to do today, why, and what else | "what should I do today" | R | as before | works |
| 9 | show or hide the day window | "show my day", "close the dashboard" | R | as before | works |
| 47 | the daily digest now, later or not today | "give me my digest", "skip today's digest" | L | nothing asked | not yet (planned) |
| 48 | fewer nudges | "no nudges for two hours" | L | nothing asked | not yet (planned) |
| 49 | the evening review | "start my evening review" | A | asks, then "yes" | not yet (planned) |
| 50 | dates of your people | "what is coming up for my people" | R | nothing asked | not yet (planned) |
| 51 | your calendar | "am I free at four" | R | nothing asked | not yet (planned) |

## Good to know

- The whole sentence has to match. "Remind me to mute yourself" is a reminder.
- "undo" takes back the last thing that was changed, for ten minutes, whichever part of me did it. Questions in between do not matter. What only restricts Jarvis is not taken back by voice.
- "No, I meant ..." changes the last thing: "use Indian English", then "no, I meant British".
- After reminders were listed, "the second one is done", "move both to Friday" and "delete that one" mean the items of that list, for ten minutes. When it is not clear which, I ask.
- After a list was read, "more", "next" and "the rest" go on with it, also only until something else is said.
- "Lock down" writes `killSwitch` to `suite.json`: Vitalis is not contacted and no spoken "yes" counts. The model and reminders go on. A person lifts it by editing the file; it counts from the next sentence on.
- "Back up my data" copies Jarvis' own data into a folder beside it. Vitalis is not included.
- These commands work in the menu bar app only, not in the terminal or on the web page.
