# Jarvis and the other apps: what to say

**Jarvis** keeps reminders, contacts and deals, notes, expenses, decisions and the weekly review. **Vitalis** is a health log. **Momentum** plans
goals and projects. **Project Wellbeing** gives advice on life. Everything is local; the model is your own.
How to connect them: [README](../README.md#connect-the-other-apps).

## Contacts and deals (Jarvis; its own file `crm.sqlite`)
| Say | What happens |
|---|---|
| add contact Alex Example at Example Co as CTO | contact and company saved |
| add lead Example Co / add deal Pilot with Example Co | opens a deal at the lead stage |
| move Example Co to proposal / we won Example Co / mark Example Co lost | stages: lead, contacted, call, proposal, won, lost |
| I called Alex Example about pricing / log a meeting with Alex Example | logged against the contact (a name it does not know is read back first; "I called him" still completes a reminder) |
| follow up with Alex Example on Friday | a normal Jarvis reminder, so it nags; remembered as a follow-up |
| who do I need to follow up with / what's in my pipeline / which applications are due | answered by code from the store |
| track application to City Grant due 15 March / mark the City Grant application accepted | application tracker |
An ambiguous name asks "which one"; nothing is guessed.

## Journal (Jarvis; its own file `journal.sqlite`)
note: the landlord wants the deposit by March · I spent 42.50 on hosting · expense 12 stationery · how much did I spend this week ·
I decided to raise prices, 70% sure · the decision to raise prices was a right call / wrong · open decisions · how calibrated am I
(after five resolved decisions; with fewer it says so instead of guessing).
Correct, undo or delete any of it by voice: see "Logging and changing things by voice" in `USING_JARVIS.md`.

## Across the suite
brief me (short daily brief) · what's due this week · what's waiting in Vitalis · weekly review (done, open, overdue, most-slipped, pipeline, applications, journal counts).

## Advice
why the first one · skip it (until tomorrow, also after a restart) · should I offer Example Co a yearly plan.
Works by typing in the terminal chat and the web page. Code picks the items and their order; the model only words them. If its answer
fails a check, or it is down, you get the same items in fixed wording. A part that cannot be read is named.
`jarvisctl advice setup` chooses what the model may see. As long as you have not chosen, a model on this Mac or in your private network may see
everything, and one anywhere else nothing about health and relationships. A choice you saved wins; health and relationship then need the model's host
typed there, and turn off by themselves when the host changes. No sentence and no model can change it. Even with it the model gets counts, never the text. `jarvisctl advice status` shows the present state;
`jarvisctl advice used` lists the ids behind the last answer.

## Health (Vitalis)
What you report about your own health (medicines, symptoms, vitals, sleep, food, training, lab results) goes **straight to Vitalis** by code, before any
model, and is not stored by Jarvis (reply history shows "(private note)"). Vitalis shows a proposal; you press OK there.
Jarvis then says how many items wait in Vitalis, as a number only. "Open Vitalis" brings it to the front.
A question ("what should I have for dinner"), a feeling ("I feel exhausted") or a remark ("my doctor is on holiday") is answered and is no health note;
start with "log" to have a feeling kept. A report with a question or a complaint in it gets both. A question about a medicine reaches no model: Jarvis
says what your list and log in Vitalis hold and sends you to your doctor or pharmacist, without a yes or no. A doctor's appointment with a day or time goes
on your reminder list and is not passed to Vitalis; "when is my doctor appointment" looks in both.
A question about your health ("how can I sleep better") is answered by Project Wellbeing, which keeps it in its own database on this Mac. The menu
item "Wellbeing answers health questions" switches that off and on again; a sentence cannot. "Read out health answers"
beside it decides whether such an answer is spoken or only shown. Momentum never gets anything about health.
Questions about what is logged are answered from the log itself, read-only and without a model: how did I sleep last night, what was my last blood
pressure, when did I last have a headache, what medicines am I taking, did I take ... today, when is my next doctor appointment. Jarvis says what is
written there and judges nothing. The switch in Vitalis that shuts Jarvis out stops this too.
If Vitalis is closed Jarvis opens it in the background; if it cannot, the sentence is dropped and Jarvis says so. Nothing is queued.
A medical emergency ("I have chest pain", "papa behosh ho gaye") gets a fixed card that starts with "Call 112 now". Crisis wording gets the crisis card
with helpline numbers. An overdose or self-injury gets both, the emergency number first. No model, no storage, and nothing is sent to Vitalis.
Both lists will miss some wording and have not been reviewed by a clinician: in an emergency, phone first. A "yes" or "no" right after the card gets a fixed reply. Until a region is chosen the card shows the India and US numbers.
A message over 8 KiB is refused with a fixed line. Spoken lines carry counts only; titles appear on screen.
The word list will miss some health wording: say it inside Vitalis if in doubt.

## Your work and your life (Momentum and Project Wellbeing)
Set up both first: [README](../README.md#connect-the-other-apps).

Both are made to run in the background on this Mac, on 127.0.0.1 only, and to use the model on your own network. Jarvis starts them and Vitalis when it starts, and
again when it needs one that is down; the menu shows which are running. It opens Docker and starts what is installed. It installs, builds and
downloads nothing, and it ends nothing by force: "Momentum: loaded, but does not answer" in the menu means that it hangs or keeps stopping. Then restart
it yourself: `launchctl kickstart -k gui/$(id -u)/dev.local.momentum-jarvis`.

The Wellbeing bridge does not start by itself. After a restart of the Mac, run it again in a Terminal window, from the Jarvis
folder, and leave the window open: `python3 Tools/wellbeing_bridge/bridge.py` (with `--model-url` if you use it, see the
[README](../README.md#project-wellbeing)).

| Say | Where it goes |
|---|---|
| how should I handle the arguments with my partner · how do I become more confident · ask Wellbeing about ... | Jarvis' own model gives the first useful sentence, usually within 2 to 8 seconds; Wellbeing goes on after 20 to 35, told what was said. Up to five sentences are read, the rest is shown |
| should I leave my job · how do I ask for a promotion · I have to choose between ... · my sister only calls when she needs something | Wellbeing as well: a career, a decision or a trouble told without a question is part of life |
| I cannot cope with work today · everything is too much right now | Wellbeing. The crisis check comes first, as with every sentence |
| how can I be more productive · how do I stop procrastinating · ask Momentum about ... | Momentum answers in 3 to 5 seconds, with a first step |
| what should I do today · plan my day · am I on track | Momentum's tasks first, then your reminders, read by code. When Momentum is down or has nothing, Jarvis answers by itself |
| tell Wellbeing that I ... · delete that from Wellbeing | kept there word for word; the second takes the last one back |
| tell Momentum my goal is to ... by 31 March | read back first, kept after your "yes"; a goal without a clear date is asked for again |
| how far am I with my goals · what projects am I working on · how are my habits going · what's planned for tomorrow · what slipped this week · when do I work best | read from Momentum's records by code, no model. An older connection of Momentum says that it needs its update |
| what does Wellbeing know about me · what are my values · where does my sister live · what did I tell Wellbeing about ... | read from what you told Wellbeing, in your own words, no model |
| what does Momentum say · is Wellbeing running | read by code, no model |

Reminders and tasks stay in Jarvis. What you report about medicine, symptoms, sleep, food or training goes to Vitalis;
crisis wording gets the card and reaches no service. Rules choose first. A personal sentence they do not know, and that is no order, is put to your own
model, which answers with one word: Momentum, Wellbeing, Vitalis, both or Jarvis. If it does not answer in three seconds, Jarvis goes on without it.
The first sentence knows nothing about you but your words, and comes only when Wellbeing may use what it has stored (below). Both parts together pass the
output check. An answer the check stops is stopped whole, never told in parts: about ordinary things it is asked for once more in other words; about medicine or a
crisis it is not, and Jarvis says that the rest is kept in Wellbeing. Research works the same way.
For the rest the model that leads may call `life_advice`, `career_advice` and `goal_add`, and the service then hears your own sentence, not the model's words.
A personal question is never searched on the web. Wellbeing keeps the questions you ask it as conversations in its own database.
What the services have stored goes to their model only when the choice of `jarvisctl advice setup` (see Advice) allows health and relationship data for exactly the host their model
runs on. `"services": false` in `suite.json` (or "lock down") switches both off.

Background parts, and how to undo each:

| Part | Address | Stop | Remove |
|---|---|---|---|
| Momentum (login item) | 127.0.0.1:8775 | `python3 Tools/momentum_bridge/service.py stop` | `... service.py uninstall` (the data stays) |
| Docker and Vitalis open at login (only if you ran `login_items.py install`) | - | quit the app | `python3 Tools/login_items/login_items.py uninstall` |

Jarvis and each service prove to each other that they know a random token before a
word of yours is sent. The token itself never travels. The files are `~/.config/project-wellbeing-jarvis/jarvis.token` and
`~/.config/momentum/jarvis.token` (owner-only); without them, or when something else answers on the port, Jarvis says that the service is
not running. Check with `python3 Tools/momentum_bridge/service.py status`.
After a change of the model's address or key: `python3 Tools/momentum_bridge/service.py settings`.

## Switches
`helpline-region.txt` in the same folder as `suite.json` holds one word, for example `IN`: whose verified crisis helpline and emergency number the plain crisis texts
name (US, UK, IE, EU, CA, AU, IN; `OTHER` for none). Without the file the region set on this Mac counts. The main crisis card shows the India and the US lines whatever it says.

`suite.json` in Jarvis's data folder: `{"healthRouting": true, "siblingsEnabled": true}`. `siblingsEnabled=false` stops every contact with Vitalis. Two more, written by voice and lifted only by editing this file: `"killSwitch": true` ("lock down": no contact with Vitalis, no spoken approval) and `"spokenApprovals": false` ("no more spoken approvals"). When the file is there but is not a plain list of true/false switches (a missing bracket, a word for a value), Jarvis is locked down, says so, and leaves the file as it is until you repair it.
