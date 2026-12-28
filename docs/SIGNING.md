# Signing: keep the macOS permissions between builds

You can skip this. Without a certificate the app is signed "ad hoc". It works, but macOS takes every new build for a new program and asks for the
permissions again.

To keep them, make a certificate once, best before you click Allow for the first time:

1. Open Keychain Access: `open "/System/Library/CoreServices/Applications/Keychain Access.app"`.
2. Menu Keychain Access, Certificate Assistant, Create a Certificate. Name `Jarvis Local Signing`, identity type Self Signed Root, certificate type
   Code Signing. Tick "Let me override defaults" and set the validity to 3650 days. Keep the rest, keychain login.
3. `security find-identity -p codesigning | grep "Jarvis Local Signing"` shows one line. "Not trusted" is expected. Change no trust setting.
4. Quit Jarvis and run `scripts/build_app.sh --install`. When macOS asks whether codesign may use the key, choose Always Allow.
5. Open Jarvis, choose **Set up permissions**, and allow them one last time.
6. Check: `codesign -d -r- ~/Applications/Jarvis.app` names a `certificate leaf`, not a `cdhash`.

Do not delete that certificate or make a second one with the same name: to macOS a new one is a new identity. `scripts/install_app.sh` refuses to
replace an app signed with it by one that is not. `--new-identity` overrides that.
