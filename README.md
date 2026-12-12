<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" height="128" alt="SimplePolish icon">
</p>

<h1 align="center">SimplePolish</h1>

<p align="center">
  <b>Talk or type sloppy. Send it clean.</b><br>
  Dictation and one-tap cleanup for iPhone and Mac.<br>
  Free. Open source. Every word stays on your device.
</p>

---

You think faster than you type, and your thumbs make typos. SimplePolish turns
rambling speech and messy typing into clean, correctly spelled writing, right
where you're already typing: in Messages, Mail, Slack, a tweet, anywhere.

No account. No subscription. No servers. After a one-time model download,
SimplePolish runs entirely on your own iPhone or Mac, even in airplane mode.

## What it does

**🎙 Record.** Say it the way you'd say it out loud. The "ums" go, punctuation
and capitals arrive, run-ons get split, and long dictation gets paragraphs.

**✨ Polish.** Already typed something? One tap fixes spelling and punctuation
while keeping your words and your voice. It catches the hard ones too:

> At least he's attempted to help humanity with his ~~phintropic~~ **philanthropic** work.

It leaves alone what should stay: names, product names, slang, `code`, and your
paragraph breaks.

## Two apps, one brain

|                  | **iPhone**                                         | **Mac**                                                       |
| ---------------- | -------------------------------------------------- | ------------------------------------------------------------- |
| How you use it   | A keyboard with a big Record button, plus Polish and Undo | Hold right ⌥, talk, let go: clean text appears where you were typing |
| Fix typed text   | **Polish** cleans the whole text box               | Select text, press **⌘⇧1**, then Replace                      |
| Lives in         | Any app's keyboard switcher                        | The menu bar                                                  |
| Needs            | iOS 17+                                            | Apple Silicon, macOS 14+                                      |

Both apps run **SimplePolish v6** (148 MB) with the same spelling, grammar,
punctuation and paragraph rules. Mac users upgrading from 4B need to download
v6 once in Settings > Cleanup. The old model is removed after v6 loads.

## Private by design

- **Speech to text** runs on-device with Parakeet (or Whisper on the Mac, if you
  prefer it).
- **Cleanup** runs entirely on-device. Core ML scores edits using the same
  model on both platforms. Spelling suggestions can differ because iPhone uses
  `UITextChecker` and Mac uses `NSSpellChecker`.
- Nothing you say or type is uploaded, logged to a server, or used to train
  anything. The only network traffic is the one-time model download, and every
  model file is pinned to a fixed version and checked against its SHA-256 before use.

## How good is the cleanup?

On a 60-case torture suite covering Jon's real iPhone polish posts (including
multi-paragraph notes up to 1,225 characters), QWERTY real-word typos, iOS
autocorrect substitutions, unseen adversarial cases, spoken stutters, and
prompt-injection traps — plus **8 brand-new unseen Dec 9–10 real iPhone posts**
never seen during training:

| Model | Size | Unseen Dec 9–10 iPhone (8) | Torture suite (60) | Adversarial unseen (16) |
| --- | --- | --- | --- | --- |
| SimplePolish 120M v4 (prior iPhone) | 88.5 MB | 1 / 8 (12.5%) | 51 / 60 (85.0%) | 14 / 16 |
| **SimplePolish v6 (iPhone CoreML ANE)** | **148 MB** | **7 / 8 (87.5%)** | **45 / 60 (75.0%)** | **15 / 16** |
| SimplePolish 4B v4 (prior Mac) | 2.49 GB | 4 / 8 strict (5 / 8 func) | 56 / 60 (93.3%) | 16 / 16 |

On brand-new unseen iPhone writing, SimplePolish v6 jumps **7×** over the
shipped 120M generative model (`1/8` → `7/8`) while peaking at **`+51.5 MB` RAM**
and **`94.4 ms/case`** on Apple's Neural Engine (zero Metal GPU). On Mac, 3 of
SimplePolish 4B's 4 torture-suite misses are optional commas or `"Wait."` vs `"wait"`
(**59 / 60** functional accuracy).

## Get it

SimplePolish isn't in the App Store yet; build it from source in a few minutes.
You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

**Mac**

```bash
./Mac/scripts/build-mac.sh --launch
```

This builds the app, installs it into /Applications and opens it. The first
launch walks you through microphone and Accessibility access and downloads the
models. Set your own signing team in `Mac/project.yml` first. More in
[Mac/README.md](Mac/README.md).

**iPhone**

```bash
xcodegen generate && open SimplePolish.xcodeproj
```

Set your team under Signing for the `SimplePolish` and `SimplePolishKeyboard`
targets, then run it on your phone. Open the app once: it walks you through
turning on the keyboard (with Allow Full Access, so the keyboard can use the
models) and downloads about 600 MB of models (Parakeet + 148 MB cleanup model).

**Both at once**, onto this Mac and a paired iPhone:

```bash
./scripts/install-both.sh
```

## Under the hood

```
App/          iPhone app: setup, recording, history
Keyboard/     the keyboard extension: Record, Polish, Undo
Shared/       Core ML cleanup, spelling and paragraph logic for iPhone and Mac
Mac/          the Mac menu bar app (its own Xcode project)
docs/         release log
```

Project files are generated by XcodeGen from `project.yml` and `Mac/project.yml`.
Changes are logged in [docs/release.md](docs/release.md).

## Credits

[GECToR](https://huggingface.co/gotutiyan/gector-roberta-base-5k) ·
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet) ·
[WhisperKit](https://github.com/argmaxinc/WhisperKit) ·
the ⌘⇧1 fix panel follows [Fixit](https://github.com/ivanrvpereira/fixit) (MIT).

## License

MIT. See [LICENSE](LICENSE). The models and libraries above keep their own licenses.
