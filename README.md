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

Both apps send the same model the same instructions from one shared file
(`Shared/CleanupPrompt.swift`), so the same sentence comes out the same on
either device.

## Private by design

- **Speech to text** runs on-device with Parakeet (or Whisper on the Mac, if you
  prefer it).
- **Cleanup** runs on-device with **SimplePolish 2B** (fine-tuned [Qwen3.5-2B](https://huggingface.co/Qwen/Qwen3.5-2B),
  Apache 2.0, 1.29 GB Q4_K_M) through [llama.cpp](https://github.com/ggml-org/llama.cpp) on the GPU.
- Nothing you say or type is uploaded, logged to a server, or used to train
  anything. The only network traffic is the one-time model download, and every
  model file is pinned to a fixed version and checked against its SHA-256 before use.

## How good is the cleanup?

On a 37-case held-out benchmark of Jon's real iPhone polish posts (up to 1,225
characters), QWERTY real-word typos, iOS autocorrect substitutions, tense
preservation, spoken stutters, and prompt-injection traps:

| Model                                | Strict 37 | Real iPhone 17 |
| ------------------------------------ | --------- | -------------- |
| Base Qwen3.5-4B (doesn't fit iPhone) | 18 / 37   | 7 / 17         |
| SimplePolish 2B v2                   | 19 / 37   | 6 / 17         |
| **SimplePolish 2B v3 (Apple Metal)** | **27 / 37** | **9 / 17**   |
| **SimplePolish 2B v3 (CUDA)**        | **28 / 37** | **10 / 17**  |

Because the task is trained directly into the weights, the prompt shrinks from
~480 tokens (6 few-shot turns) to ~100 tokens, cutting prefill latency and
keeping peak keyboard memory well below iOS's ~177 MB Jetsam limit.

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
models) and downloads about 1.8 GB of models.

**Both at once**, onto this Mac and a paired iPhone:

```bash
./scripts/install-both.sh
```

## Under the hood

```
App/          iPhone app: setup, recording, history
Keyboard/     the keyboard extension: Record, Polish, Undo
Shared/       cleanup model, prompt and paragraph logic shared by both iPhone targets
Mac/          the Mac menu bar app (its own Xcode project)
docs/         release log
```

Project files are generated by XcodeGen from `project.yml` and `Mac/project.yml`.
Changes are logged in [docs/release.md](docs/release.md).

## Credits

[Qwen3.5](https://huggingface.co/Qwen) by Alibaba (Apache 2.0) ·
[llama.cpp](https://github.com/ggml-org/llama.cpp) ·
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet) ·
[WhisperKit](https://github.com/argmaxinc/WhisperKit) ·
the ⌘⇧1 fix panel follows [Fixit](https://github.com/ivanrvpereira/fixit) (MIT).

## License

MIT. See [LICENSE](LICENSE). The models and libraries above keep their own licenses.
