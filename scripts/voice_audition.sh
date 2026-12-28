#!/bin/bash
# Plays every installed female English voice so you can choose one. Makes sound. Changes nothing.
# Choose in the menu bar: Jarvis icon, Voice. Better voices can be downloaded in System Settings, Accessibility, Spoken Content.
LINE="${1:-}"
[ -n "$LINE" ] || LINE="Your five o'clock call is in ten minutes, and the invoice is still not sent."
for v in Samantha Ava Zoe Allison Susan Serena Kate Karen Moira Tessa Tara Kathy Flo Sandy Shelley; do
  say -v '?' | grep -q "^$v[ (]" || continue
  echo "$v"; say -v "$v" "My name is $v. $LINE"
done
