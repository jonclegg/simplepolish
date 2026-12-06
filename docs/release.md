# Release log

## 2026-12-05 — Ready for the App Store ([#12](https://github.com/jonclegg/simplepolish/pull/12))

- **For users:** a fresh install now shows the download size (1.76 GB) and
  waits for a tap on Download before fetching the models, as App Review
  requires. Phones that already have both models skip the question. The
  keyboard no longer crashes in text boxes that don't identify themselves to
  it, such as the Messages compose field, where it used to fall back to the
  Apple keyboard as soon as it appeared.
- **Operator:** `AppStore/` holds the store listing, review notes,
  screenshots and the checklist of App Store Connect steps only the account
  holder can do. `./scripts/release-appstore.sh archive|export|upload` makes
  the Release archive and, once approved, the signed `.ipa` and the upload
  (needs an App Store Connect API key). The iPhone app and keyboard now carry
  privacy manifests. The Mac app stays a notarized direct download. A free
  app costs nothing beyond the developer membership already paid.

## 2026-12-05 — Dev builds install from wooten-labs.com ([#11](https://github.com/jonclegg/simplepolish/pull/11))

- **For users:** install dev builds from https://wooten-labs.com/simplepolish/dev/
  in Safari on the iPhone. The old yallware.com page is no longer updated.
- **Operator:** `buildtail --repo . --ota` now uploads to the wooten-labs.com
  bucket and CloudFront. Needs the buildtail change that makes its /builds/
  page link to the site it publishes to. Same few cents a month on S3.

## 2026-12-05 — Polish works in web text boxes with paragraphs ([#9](https://github.com/jonclegg/simplepolish/pull/9), [#10](https://github.com/jonclegg/simplepolish/pull/10))

- **For users:** Polish in a text box on a web page (Hacker News replies,
  for example) no longer stops with "The text changed while polishing" when
  the text has a blank line between paragraphs, and the polished text no
  longer comes out with its first words in the middle. Undo, and a second
  Polish after it, work there too. Polish into such a box now types the
  whole result at once instead of flowing in.
- **Operator:** none. No new running cost.

## 2026-12-05 — MIT license ([#7](https://github.com/jonclegg/simplepolish/pull/7))

- **For users:** SimplePolish's code is MIT licensed, so anyone may use,
  change and share it. The models and libraries it uses keep their own licenses.
- **Operator:** none. No new running cost.

## 2026-12-05 — iPhone home is your history, with Copy ([#8](https://github.com/jonclegg/simplepolish/pull/8))

- **For users:** the iPhone app opens to a list of everything you've said or
  polished, newest first, each with a Copy button; tap an entry for before and
  after. Record sits at the bottom. Setup (models, microphone, keyboard) shows
  at the top only while something isn't ready; otherwise it, the Try box and
  Clear History are under ⚙︎ Settings.
- **Operator:** none. No new running cost.

## 2026-12-05 — Public, with a new README ([#6](https://github.com/jonclegg/simplepolish/pull/6))

- **For users:** the repo is public. The README explains what SimplePolish does
  on iPhone and Mac, that it's free and runs entirely on-device, and how to
  build both apps from source.
- **Operator:** none. No new running cost.

## 2026-12-05 — The Mac app is SimplePolish too ([#4](https://github.com/jonclegg/simplepolish/pull/4))

- **For users:** the Mac app, until now Dogball Whisper, is called SimplePolish
  and wears the iPhone app's icon. Because it's a new app to macOS (new bundle
  ID `com.jonclegg.SimplePolishMac`), the first launch asks again for the
  microphone and Accessibility and starts with default settings. Models now
  live in `~/Library/Application Support/SimplePolish`: rename the old
  `~/Library/Application Support/DogballWhisper` folder to `SimplePolish` to
  keep any Whisper model you downloaded. Qwen3.5-2B downloads once either way.
- **Operator:** delete `/Applications/Dogball Whisper.app` after installing.
  Releases now publish to this repo, and notarizing needs a keychain profile
  named `SimplePolish` (`xcrun notarytool store-credentials SimplePolish`).
  No new running cost.

## 2026-12-05 — Switch cleanup model to Qwen3.5-2B ([#5](https://github.com/jonclegg/simplepolish/pull/5))

- **For users:** Polish and dictation cleanup on both the iPhone keyboard and
  the Mac app now run **Qwen3.5-2B** (4-bit GGUF, 1.28 GB) instead of S1-mini.
  - Fixes both common typos (`definately`, `accomodate`, `wierd`) and far
    phonetic misspellings (`phintropic` -> `philanthropic`, `burcracy` ->
    `bureaucracy`) while preserving proper nouns, tech terms, slang, and
    already-correct wording (70/71 on the 71-case benchmark vs 41/71 for
    S1-mini).
  - Real short text (`wait`, `please`, `lol`, `brb`, etc.) never returns empty
    anymore; only pure filler sounds (`um`, `uh um like`) return empty.
  - Uses ~35 MiB less peak dirty RAM in the iPhone keyboard extension on long
    pieces (~96 MiB vs ~132 MiB) thanks to Qwen3.5's hybrid architecture, though
    cleanup runs ~3× slower (~2.3 s short / ~9–10 s for a 150-word note on
    iPhone Air; Mac dictation cleanup timeout raised from 3 s to 12 s).
- **Operator:** On iPhone, existing installs automatically download
  `Qwen3.5-2B-Q4_K_M.gguf` (1.28 GB, pinned on HuggingFace, free, Apache 2.0)
  on next launch and remove the superseded `s1-mini-q4_k_m.gguf` once checksum
  verification passes. On Mac, existing installs open Settings > Cleanup and
  click Download once (until downloaded, dictation inserts the raw transcript);
  after verification, the old `s1-mini-q4_k_m.gguf` is deleted automatically.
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
