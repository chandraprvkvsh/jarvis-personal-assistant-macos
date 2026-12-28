# Saying "stop" while Jarvis talks

Needs **hands-free on**. With hands-free off the microphone is closed while Jarvis talks, so only the talk key (Ctrl+Option+J) stops it; that key
stops it at once in both modes.

Words: "stop", "stop talking", "stop speaking", "stop it", "be quiet", "quiet", "enough", "shut up", with or without "Jarvis" in front.

## What it can and cannot do

- A spoken stop ends the talking. It approves, confirms, deletes and starts nothing. A question that was cut off is not answered by a "yes" from the
  room: the request has to be made again, with the name.
- After it, the next request needs no name when the turn was a spoken one that goes on; otherwise it needs "Jarvis".
- A stop word that Jarvis' own sentence holds (or one that sounds like it) counts only with "Jarvis" in front.

## Before the answer is spoken

"Stop" (or the other words above, "cancel" excepted) said after a request and before its answer is read out: the answer is shown and not read. It
undoes and cancels nothing; what was asked is still done. A question hushed this way opens no microphone for a "yes" from the room, and its read-back cannot be approved by voice. A "yes" to any other question hushed this way does nothing yet: the question is read out first, and then takes its answer. While a safety card is on
screen nothing is hushed. It needs the microphone open, so not with hands-free off or paused.

## How it hears you

While Jarvis talks, a separate recogniser (`StopEar`) gets the microphone with everything silenced that is not clearly louder than Jarvis' own voice
(`EchoGate`, twice the usual level). Its text can only stop. The recognisers for requests and emergencies get the same audio as before.

## How well it works

Speak clearly louder than Jarvis. A stop takes effect after one to two and a half seconds.

So on the built-in loudspeaker it depends on how loud Jarvis is at the microphone. For that there is the menu item **Hear "stop" over the loudspeaker
(trial)** (`echoCancel` in `voice.json`): macOS takes Jarvis' voice out of the microphone while it talks. It is off by default. It may make other sound quieter or change how well the name is heard. If it does not start on a Mac, the plain
microphone is used.
