# Release log

## 2026-12-05 — The Mac app is SimplePolish too

- **For users:** the Mac app, until now Dogball Whisper, is called SimplePolish
  and wears the iPhone app's icon. Because it's a new app to macOS (new bundle
  ID `com.jonclegg.SimplePolishMac`), the first launch asks again for the
  microphone and Accessibility and starts with default settings. Models now
  live in `~/Library/Application Support/SimplePolish`: rename the old
  `~/Library/Application Support/DogballWhisper` folder to `SimplePolish` to
  skip downloading S1-mini (about 480 MB) and any Whisper model again.
- **Operator:** delete `/Applications/Dogball Whisper.app` after installing.
  Releases now publish to this repo, and notarizing needs a keychain profile
  named `SimplePolish` (`xcrun notarytool store-credentials SimplePolish`).
  No new running cost.

## 2026-12-05 — The Mac app joins the repo

- **For users:** nothing changes in either app yet. The Mac app (Dogball
  Whisper) now lives in this repo under `Mac/`, with its history, beside the
  iPhone app, and both ask S1-mini in exactly the same words from one shared
  file, so they behave the same on the same text.
- **Operator:** `./scripts/install-both.sh` installs the Mac app and the iPhone
  app together. Push the `mac-v0.1.3` tag (or a later one) once this merges, so
  the Mac build can name its version. No new running cost.

## 2026-12-04 — Polish keeps your paragraph breaks

- **For users:** Polish in the keyboard leaves your paragraphs where you put
  them. Each paragraph is cleaned on its own, so Polish no longer joins two of
  your paragraphs or starts a new one mid-thought. It still adds a break where
  one belongs: in a paragraph of 5 or more sentences, or where a sentence opens
  a new topic ("Also", "Anyway"). Record still adds paragraph
  breaks to dictation, which arrives as one run of words.
  SimplePolish now has an app icon (the Whisper Polish icon) instead of a blank square.
- **Operator:** none. Install from Xcode, or OTA with
  `buildtail --repo . --ota` (new `.buildtail.yml`), which publishes to
  https://yallware.com/simplepolish/dev/. Hosting is a few cents a month on S3.

## 2026-11-22 — First version

- **For users:** a keyboard with Record (speech to clean text, through the
  app) and Polish (cleans up the whole text box), plus Undo. The app shows
  setup step by step, whether the keyboard is on, a box to try it in, and a
  History of every Record and Polish. All on the phone.
  Polish adds paragraph breaks at topic changes and keeps paragraphs to 3
  sentences or fewer. The keyboard is one big Record button with Undo and
  Polish beside it and a Keyboard button that switches back to your other
  keyboard; text flows in as it's typed, and each action confirms itself.
  Recording is a full screen with a timer and a waveform that follows your voice.
  Long recordings and long text are cleaned in pieces, so there's no length limit.
- **Operator:** none. Install from Xcode. First launch downloads about 1 GB of
  models (Parakeet from our CloudFront mirror, a few cents of transfer per
  install; S1-mini from HuggingFace, free).
