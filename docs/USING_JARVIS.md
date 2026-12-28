# Using Jarvis

## Starting it
- **First time:** `scripts/build_app.sh --install`, then open **Jarvis** from `~/Applications` (Spotlight finds it too).
- A **J** appears in the menu bar (an ear while hands-free listens). There is no Dock icon on purpose.
- **After every new install** macOS permissions are lost: **J** menu, **Set up permissions**, **Allow**. If no prompt comes, turn Jarvis on in System Settings, Privacy & Security.
- **Every login:** menu bar icon, **Open at login** (a tick means on). It uses the system's own login item setting, so you can also
  switch it off in System Settings, General, Login Items.
- **Quit:** menu bar icon, Quit.

## Tips
- "Tell me more" without the name is often lost. Say "Jarvis, tell me more".
- "Jarvis" is sometimes misheard. The talk key is the most reliable way in.
- Spoken crisis phrases that are not plain English are sometimes missed, so no card may appear. In danger, phone: see [Emergencies](#emergencies-and-hard-moments).
- Advice can take 4 to 14 seconds; the plan for your day can take longer.
- A research question with a word like "family" may be refused as private.

## Talking to it (no typing)
Hold **Control + Option + J**, speak, let go. Jarvis shows what it heard, answers aloud, and does it.
The first time, choose **Set up permissions** in the menu and click Allow for Speech Recognition, Microphone and Notifications.
Speech is turned into text on the Mac itself. Only that text is sent to your model server.

| Say | What happens |
|---|---|
| "Remind me to call the dentist at 3" | adds it with a due time |
| "Remind me to send the invoice at 5 and the board deck by Friday" | two tasks, each with its own time |
| "Remind me to take vitamins every day at 9" | recurring |
| "Stretch every hour" / "Remind me to check the build every 30 minutes" | repeats within the day, from 15 minutes up; the next one is counted from when you tick it off |
| "No reminders for two hours" / "Mute reminders until 4 pm" / "Reminders back on" | holds everything back except timers and alarms, a week at most; what comes due waits |
| "Clear my done tasks" / "Delete the bank and the domain reminders" | names all of them and asks for one yes |
| "How long is left on the timer" / "What alarms do I have" / "Open decisions" | read from the list, no model |
| "Where is my gym bag" / "What do you know about me" | your own remembered words, no model |
| "Remember that my gym bag is in the car" / "What do you know about me" | memory |
| "Done" / "I called him" / "I sent the invoice" | checks off the reminder that just fired, or the one you name; one word alone is asked first |
| "Snooze that for 10 minutes" / "Move the dentist to tomorrow at 9" | snooze or reschedule |
| "Undo" | takes back the last change (ten minutes to change your mind) |
| "Delete the vitamins" then "yes" | asks first. By voice it is read back, then a spoken "yes" is enough; Jarvis says how to restore it |
| "Restore the vitamins" / "bring back the gym bag" | brings back a deleted task (kept) or a forgotten fact (kept 30 days) |
| "Be nice to me" / "Turn quiet hours off" / "Turn quiet hours on" | mercy mode, quiet hours (22:00 to 08:00 by default). Wake-ups, alarms and timers you ask for still ring in them |

## Hands-free: just say "Jarvis" (macOS 26 or later)
Menu bar icon, **Hands-free (wake word)**. It is off until you turn it on, and the choice is remembered. Then start a sentence with the name:

| Say | What happens |
|---|---|
| "Jarvis, remind me to call the bank at six" | the same as with the hotkey |
| "Jarvis" ... (pause) ... "what do I have today" | the name alone works too; you have about eight seconds |
| "Jarvis, listen" | takes down a long request; ends with "that's all", "over", or a few seconds of silence |
| "Yes" / "the second one" | after Jarvis asked something, answer without the name (about eight seconds) |
| "Jarvis, never mind" | drops the request |
| "Stop", "stop talking", "be quiet", "enough" (with or without "Jarvis") | stops it talking; hands-free must be on. On loudspeakers only if you are clearly louder than Jarvis, or with the menu item Hear "stop" over the loudspeaker (trial). The hotkey always works. See [SPOKEN-STOP.md](SPOKEN-STOP.md) |
| "Jarvis, stop listening", "Jarvis, pause", "pause Jarvis" (typed too) | hands-free off, until you press the hotkey or use the menu; nothing is asked back |
| "Jarvis, stop listening for an hour" / "until five" | a pause that ends by itself, also across a restart; the menu shows until when |

- The name must come first, after a short pause. "I told Jarvis yesterday" does nothing.
- Two recognisers listen for the name, because one alone misses it often in noise. Together they use more processor time, and a sentence that
  starts with "Java is ..." can wake it. `"secondEar": false` in `voice.json` in the data folder goes back to one; restart the app.
- Advice is read out while the model still writes it, one checked sentence at a time. Health and relationship questions still wait for the whole
  answer. If a later sentence fails a check, Jarvis stops, takes it back, and never gives that answer to the model again. "Stop" or the key ends it.
- `"player": true` in `voice.json` plays speech through Jarvis' own player; restart the app. Off by default.
- **Speak replies** in the menu, or "mute yourself", silences the voice until you switch it on again, also after a restart. Everything is still shown.
- When the panel comes up by itself (a reminder, a warning) it does not take the keyboard. Close it with the cross or Esc. **Approve** and **Reject**
  work once the panel has stood still for a second, so a click meant for another window approves nothing.
- The menu, the icon and the small panel always say in words whether it listens. macOS shows its own microphone sign the whole time.
- It stops listening by itself while the screen is locked, while another app records (a call), and on battery (`"wakeOnBattery": true` in
  `voice.json` in the data folder changes that; restart the app). In a noisy room it pauses for five minutes.
- Everything said near the Mac is turned into text in memory, on the Mac, to find the name. Without the name it is dropped: not stored, not
  shown, not sent. After the name, your request goes the same way as a typed one.
- **Voice** in the same menu picks the voice; `scripts/voice_audition.sh` plays them all. **Download speech model** is only needed if Jarvis says it is missing.
- With hands-free off, hold-to-talk works exactly as before.
- The menu names the talk key, and during a timed "stop listening" it has **Resume listening now**.
- A talk-key recording ends by itself after 90 seconds, with hands-free on or off. With hands-free off it also ends when the microphone changes while you speak. Then nothing is sent and Jarvis says so on screen; only words of an emergency still bring up a safety card.
- Your choice outlives a restart; Jarvis then says once "Hands-free is on." If macOS takes the microphone permission away (a rebuilt app often loses
  it), hands-free is paused, not off: Jarvis says so once, the menu shows it, and it goes on by itself when you allow the microphone again.
- `scripts/print_keepalive_plist.sh` prints a launchd job that would restart Jarvis after a crash. It only prints; whether to use it is your decision.

### Settings and everything else by voice
"Jarvis, what can you do?" lists it; the full table is in [VOICE_COMMANDS.md](VOICE_COMMANDS.md). Examples: "read the overdue ones", then "more"; "quiet hours from ten to seven";
"change your voice"; "mute yourself"; "are you all right"; "back up my data"; "stop sharing health with the model"; "lock down".
- What restricts Jarvis happens at once. What loosens it is asked first ("Shall I?"). A few things need your hands, and Jarvis says which and where.
- Jarvis does not control the screen, the mouse or the keyboard. "Use my computer to ..." gets that as its answer.
- "Undo" takes the last change back, for ten minutes, whichever part of Jarvis made it. Questions in between do not matter. It goes back one change.
- "No, I meant British" changes the last setting; the first one is taken back in the same step. What asked for a "yes" asks again.
- "Open Vitalis" brings it to the front. What waits there is still saved or discarded by your click.
- "Open calendar" and "run evening lights" work for what you list by hand: [LAUNCH_ALLOWLIST.md](LAUNCH_ALLOWLIST.md). Without a list nothing opens.

### "That one"
After Jarvis has read reminders out, point at them for ten minutes: "the second one is done", "move that one to Friday at five", "delete both".
- By voice only what was read aloud counts; typed, everything on screen.
- "Move the first one" asks "To when?". When it is not clear which one you mean, it asks that. An unanswered question is dropped, and it says so.
- Deleting asks first, as always.

### Several things in one sentence
"Jarvis, add a task to send the report by Friday, move the plumber to Monday and read me my day."
- Jarvis reads every step back by number. One "yes" does all of them, in order; "no" does none. Reading and small settings (quiet hours, pace, mute) need no yes when nothing else is in the sentence.
- It can add, move and finish reminders, save a note, set a follow-up, read a list or the brief, and change those small settings. At most five changes.
- It does not delete in such a sentence. What it leaves out it names ("Not part of this: ...").
- If one step fails, it stops there and says what was done and what was not. "Undo" takes the whole sentence back, for ten minutes, as long as nothing else changed.
- This needs the model, to take the sentence apart. Without it, or when the pieces do not fit your words exactly, nothing is done and you say them one at a time.

## When it mishears
- The panel, **Last turns: what I heard, what I did**, shows the last five turns. It is kept in memory only. Health, secrets and safety cards show no words.
- **"Report that"** (or "you heard that wrong") saves the last sentence and answer to `misheard.jsonl` in the data folder, readable by you only; nothing sends it anywhere.
  **"Jarvis, that was wrong"** saves it too and then does what it did before, so it can take back the last change.
  Private turns (health, relationships, secrets, safety cards) are not saved.
- One word alone ("done") asks before it ticks a reminder off; answer "yes". "I called him" and "did it" work as before.
- "Give me my briefing" says what is open, the longest late item and what comes next.

## Logging and changing things by voice (nothing to click)
| Say | What happens |
|---|---|
| "Note that the office opens in March" / "I spent 500 rupees on lunch" / "I decided to raise prices, 80 percent sure" | stored at once and read back |
| "I called Alex about pricing, remind me to follow up with them on Friday" | the call is logged and a follow-up reminder set |
| "Move Example Co to proposal" / "We won Example Co" / "Alex is now at Sample Co" | the deal or the contact changes |
| "Make it Friday" / "Make it 600" / "No, I meant Sam" / "Not March, April" | corrects what was just said, reminders too; what you do not name stays (a new day keeps the time) |
| "Undo that" / "Delete that" | takes the last change back, whole, for ten minutes |
| "Delete the last note" then "yes" | asks first, by voice too; no click needed |
| "Restore the note about parking" / "restore Alex" | brings back a deleted note, expense, decision, contact, deal, call or application, up to 30 days later |
| "I met Robin" (nobody it knows) / "the client called" | a guess: read back first, stored only after your "yes" |
| "Kal subah 9 baje yaad dilana ki deck bhejna hai" | Hinglish reminders, by rules, also without the model |

- A name that fits two people is asked about. Names match whole words, so "Ann" is never "Joanna".
- Health ("log gym 45 minutes", "my BP was ...") goes to Vitalis as a proposal and waits for your click **there**. That click is on purpose.
- "Undo" goes back one change, never to an older one. If something else changed the entry since, it is left alone.
- "Yes" to a guess counts only after the read-back has finished, with the screen unlocked, at most six times an hour; else use the card. The same goes for the "yes" to a deletion.

## "What should I do today?"
Ask it by voice or by typing. By voice Jarvis first says "Let me look at that.", then names at most three things with the reason for each,
drawn from your reminders, follow-ups, deals, deadlines and journal, and says what it used. It takes about half a minute to hear.

| Say next (ten minutes) | What happens |
|---|---|
| "why?" | the reasons, for the first one if you name none; "that" then means this one |
| "push that to tomorrow" | moves it by a day at the same time ("undo" takes it back) |
| "done" / "skip it" / "what else" | ticks it off / hides it until tomorrow / the next ones |
| "drop it" | read back first; a spoken "yes" deletes it (or click **Approve**) |

- What you typed is answered by typing or clicking; a spoken "yes" does not count for it, and the other way round.
- When the model is down the same items are said in Jarvis' own fixed words.
- The line at the bottom of the panel always says what the model may see. Click it, or use the menu (**Advice setup**), to change that. It covers
  every request, not only advice: when health or relationships are not shared, a reminder or question with such words is handled by the rules alone and its title is not sent. As long as you have chosen nothing, a model on this Mac or in your private network may see everything. Once you
  have saved a choice, health and relationship counts stay out until you type the model's host there; they stop again if the host changes. It cannot be done by voice.
- Some changes are read back with a two-word code. Hold the hotkey while you say the code, or click.

## A conversation
- With hands-free on, Jarvis listens for eight more seconds after each spoken answer. No name needed: ask on, correct ("no, make it four"), "undo", "add milk too".
- Words that do not sound meant for Jarvis are dropped silently. "Thanks", "that's all" or "stop" ends it. After six sentences or three minutes the name is needed again.
- Not after a safety card, a health answer or a typed request, not while something waits for approval, not in a noisy room, and not with hands-free off.

## Research

Say "research the best power bank under 2000 rupees on Amazon.in", "do a deep dive into term insurance" or just "find me the best earphones under 2000 rupees". Jarvis says what it is looking into and works in the background, usually for half a minute to a minute and a half; you can go on using it. It then says the pick, the price with the site it was read on, one reason and one caveat. All findings with links are on the panel and stay on this Mac for 7 days. A question with one plain answer ("research when the Howrah Bridge was opened") is a single search.

- Afterwards: "why that one", "what is the second option", "which is the cheapest", "how much is it", "send me more details", or a question of your own ("is it allowed on a flight").
- "Stop" silences the voice. "Cancel the research" ends the work.
- In quiet hours it does not speak up; ask "what did you find".
- A price that could not be read in the shop itself is said to come from elsewhere, or that there is none. Prices change: check before you buy.
- Health questions with amounts (grams, doses) are not told, only linked: the safety check for health texts decides.
- Needs the search program, which is **not public yet** ([OPTIONAL_PARTS.md](OPTIONAL_PARTS.md)), and the local model. Without it Jarvis says that it cannot search.

## When Jarvis speaks first
Off until you say **"speak up when it matters"** and agree.

| When | What |
|---|---|
| Morning | "Good morning. Three things today, and one is late. Want to hear them?" (not when the daily digest is on) |
| Afternoon | something has been late for two hours: "Two things are late. Shall we look at them?" |
| Evening | nothing about work in today's life log: "Want to tell me?"; without the life log it offers the evening review |

- Three a day at most (the digest and dates count too), 90 minutes apart. Never in quiet hours, with the screen locked, in a call, during a talk, within ten minutes
  of a safety card, or when nobody has touched the Mac for ten minutes. The same late thing at most once a week and twice in all. Two that you ignore: silent for the day.
- Unasked it says numbers only, never a title or a name. It does nothing without your answer.
- **"Stop that"** ends this kind for good, **"be quiet today"** the rest of the day, **"stop checking in"** all of it. "Why did you say that?" gives the reason.

## The voice
Jarvis speaks with a neural voice made on this Mac (Kokoro: "Heart", or "Bella" in the menu, **Voice**), when its files are there (`Tools/kokoro_voice/README.md`).
It has no network access. When it is missing, fails or needs longer than 1.5 seconds, the best system voice speaks. Choosing a system voice switches it off.

## Good morning, evening review, birthdays
| Say | What happens |
|---|---|
| "Good morning" | the day in a few sentences: what is late, today's times, dates that are near, what you left open last night |
| "Skip today's digest" | not today; tomorrow as usual |
| "Turn on the daily digest at 8:30" / "Turn off the daily digest" | Jarvis says it by itself once a day. Off until you ask for it |
| "Evening review" | three short questions. Answer, "skip" or "stop"; each answer is saved as you give it |
| "Turn on the evening review at 9" | one line in the evening that it is ready |
| "Remember our anniversary is June 3" / "Asha's birthday is March 12" | reminded three days before and on the day |
| "When is our anniversary" / "Any birthdays coming up" | reads the dates |
| "I appreciated that ..." | keeps the note |
| "Forget that" | takes back what was just saved |
| "Forget our anniversary" / "Forget everything about Asha" / "Delete evening answers older than 30 days" | asks first. By voice it is read back, then a spoken "yes" |
| "Undo" right after, or "Restore our anniversary" / "Restore everything about Asha" | brings it back, up to 30 days later |
| "Export my rituals" | a readable file in the `exports` folder of the data folder |

- By itself Jarvis speaks at most five such lines a day, never in quiet hours, while the screen is locked, during a call or in the middle of
  an evening review. Your own reminders are separate and unchanged.
- Names of people are not spoken: you hear "1 reminder for people you care about". `jarvisctl rituals speak-names on` changes that, at the keyboard only.
- No date, evening answer or appreciation saved here goes to the model. Health answers are not kept here; Vitalis is offered them.
- An answer ends after about a second of silence. For a long one say "Jarvis, listen" first.
- "Forget everything about ..." covers dates, evening answers, appreciations and memories. Reminders, contacts, journal notes, Vitalis and
  older backups or exports stay as they are, and Jarvis says so.
- At the keyboard: `jarvisctl rituals list`, `export FILE`, `forget NAME` (to the trash, 30 days), `purge DAYS` (deletes evening answers for good, those in the trash included; the daily copies in `backups/` keep them for up to 30 days, the last two copies until newer ones take their place; no voice command does that). Everything is in `rituals.sqlite` in the data folder.

## Emergencies and hard moments
**In danger or thinking of harming yourself: phone now.** Call your local emergency number (112 in India and the EU, 911 in the US and Canada, 999 in the UK, 000 in Australia).
India: **112** (emergency), **Tele-MANAS 14416** (free, any hour; also 1-800-891-4416).
Do not rely on the card: spoken Hinglish crisis phrases are sometimes missed.

A medical emergency ("my father collapsed") is answered with the number to call, before anything else. A sentence about harming yourself gets a
card with helplines, read aloud if you said it, and a question: answer yes or no by voice or with the buttons. Typed ones are only shown.
Nothing of this is stored or sent to the model. The card stays until you close it. The word lists are finite and will miss some wording.

## The "my day" window (what is open, what is done)
Say any of these: **"Show my day"**, "open the dashboard", "show me everything", "what did I do today", "how is my day going",
"give me my briefing". Jarvis opens a window and says a one-line summary, for example "2 open, 1 of them overdue. 3 done today."
The window groups the day into **Overdue**, **Today**, **Later**, **No time set** and **Done today** (with the time each was done),
with a progress bar. It has its own text box, and it refreshes by itself while it is open.
Say **"close the dashboard"** (or "hide the window") to put it away. You can also open it from the menu bar icon (**Show my day**)
or the **My day** link in the small panel.
These commands are handled by the app itself, with no model call, so they are instant and work when the model server is down.

## Where the model runs, and how light the app is
Nothing heavy runs on the Mac. The model is whatever server your configuration points at (`LOCAL_LLM_BASE_URL`, `LOCAL_LLM_API_KEY`,
`LOCAL_LLM_MODEL`, in the shared local-llm env file; the terminal tools also take them from the environment). The app sends it the sentence you said and the titles of
your open tasks and, for some requests, recent talk or saved items. It has a rule-based fallback if the server is unreachable. The app is small, wakes on one timer every 15 seconds, and with hands-free off uses
speech recognition only while the key is held. Hands-free listens all the time and uses more battery.
