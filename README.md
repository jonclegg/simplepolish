# SimplePolish

Two apps that clean up text with the same on-device model, Qwen3.5-2B (Q4_K_M):

- **iPhone** (`App/`, `Keyboard/`): a keyboard with two buttons. **Record** turns
  what you say into clean text and types it; **Polish** cleans up the text you
  already typed. Everything runs on the phone.
- **Mac** (`Mac/`, currently still named Dogball Whisper): hold right ⌥, talk,
  let go, and clean text appears where you were typing; select text and fix it
  the same way. Everything runs on the Mac. See `Mac/README.md`.

Both share the model spec, prompt, and output guards in
`Shared/CleanupPrompt.swift`, so a change there changes both apps.

## Install both

    ./scripts/install-both.sh

That builds the Mac app into /Applications and installs the iPhone app on the
paired phone through buildtail (`.buildtail.yml`). The Mac build needs a
`mac-v*` release tag in the repo (`git fetch --tags`).
