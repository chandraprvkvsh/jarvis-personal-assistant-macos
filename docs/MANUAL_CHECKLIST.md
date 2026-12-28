# Manual checklist (things only a person can verify)

The automated tests cannot click macOS permission dialogs or speak into a microphone. Run these once on the real Mac.

1. **Permissions.** Open the app, menu bar icon, "Set up permissions". Allow Speech Recognition, Microphone, Notifications.
   Expected: the menu shows all three as authorised.
2. **Hold-to-talk.** Hold Ctrl+Option+J, say "remind me to call the dentist in two minutes", release.
   Expected: the panel shows what you said, Jarvis answers (spoken in the voice chosen in the menu), the task appears.
3. **Reminder banner and voice.** Wait for the due time. Expected: a macOS banner and a spoken line. Ignore it for ten minutes: a sharper line.
4. **Check off by voice.** Hold the hotkey and say "I called the dentist". Expected: marked done, with a quip.
5. **Memory by voice.** Say "remember that my gym bag is in the car", quit and reopen the app, then say "what do you know about me".
6. **Sleep and wake.** Close the lid or sleep the Mac across a due time, then wake it. Expected: exactly one reminder, not a burst.
7. **My day by voice.** Hold the hotkey and say "show my day". Expected: the "Jarvis: my day" window opens and Jarvis says the counts; say "close the dashboard" and it closes. Also try the menu item "Open at login" and confirm it appears in System Settings, General, Login Items.
8. **Mercy and quiet hours.** Say "be nice to me" and "quiet hours on". Expected: confirmations, and no reminders at night.

9. **Hands-free.** Turn on Hands-free in the menu. Say "Jarvis, what do I have today?" from your usual seat, with speakers and with headphones.
   Expected: it wakes, answers, and does not wake from its own voice or from ordinary talk.

Please report what fails, with your Mac model and macOS version.
