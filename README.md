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

**🪄 Big Polish (iPhone, optional).** A much bigger model (Gemma 4 E4B, 5 GB
download in Settings) that also rewrites awkward sentences while keeping names
like Opus, Figma or Siobhan exactly as written. It's too big for a keyboard, so
it runs in the SimplePolish app, which stays running in the background for 30
minutes after you open it. The keyboard can then rewrite your text in place
using the CPU. A 58-word paragraph took about 20 seconds on an iPhone Air.
If the app isn't running, it opens, and the
keyboard puts the result in when you tap ◀ to go back.
How it was chosen: [docs/big-polish.md](docs/big-polish.md).

**History on iPhone.** Tap an entry to edit the result, run Polish or Big
Polish again, or expand Original to see the source text. Save updates the
entry without changing what you already typed in another app. Copy shows
a checkmark and “Copied” for two seconds.

## Two apps, one brain

|                  | **iPhone**                                         | **Mac**                                                       |
| ---------------- | -------------------------------------------------- | ------------------------------------------------------------- |
| How you use it   | A keyboard with a big Record button, plus Polish and Undo | Hold right ⌥, talk, let go: clean text appears where you were typing |
| Fix typed text   | **Polish** cleans the whole text box               | Select text, press **⌘⇧1**, then Replace                      |
| Lives in         | Any app's keyboard switcher                        | The menu bar                                                  |
| Needs            | iOS 17+                                            | Apple Silicon, macOS 14+                                      |

Both apps run **SimplePolish v10** (358 MB download) with the same spelling,
grammar, punctuation and paragraph rules. An install with an older cleanup
model downloads v10 once; the old model is removed once v10 is installed (on Mac, download it in
Settings > Cleanup).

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

Measured on frozen test sets built from published collections of real mistakes
(phone typing from the ITE study, Wikipedia's common misspellings,
TOEFL-Spell, learner grammar corpora, and GoEmotions Reddit sentences). No
rule or model was tuned against them; see
[scripts/frozen](scripts/frozen/README.md). The v10, v9, and v8 columns are the
app's own pipeline run on a Mac.

| | SimplePolish v10 (358 MB) | SimplePolish v9 (358 MB) | SimplePolish v8 (147 MB) | SimplePolish 4B (2.49 GB, earlier Mac model) |
| --- | --- | --- | --- | --- |
| Phone typing mistakes fixed | 75.1% | 75.7% | 73.9% | 69.9% |
| Badly wrong words fixed | 145 of 362 (40.1%) | 153 of 362 (42.3%) | 142 of 362 (39.2%) | 81 of 362 (22.4%) |
| Wikipedia misspellings fixed | 94.0% | 92.6% | 93.8% | 97.4% |
| Learners' misspellings fixed | 95.4% | 94.1% | 93.7% | 94.1% |
| Correct text left unchanged | 98.4% | 98.2% | 97.4% | 97.4% |
| Clean phone text left unchanged | 95.9% | 94.9% | 94.5% | — |
| Informal Reddit sentences left unchanged | 94.3% (283 of 300) | 94.7% (284 of 300) | 95.0% (285 of 300) | — |

On the held-out learner grammar frozen set, v10 improves over v9 on 5 of 7
error categories and clean-text preservation while cutting model forward passes
roughly in half (8.1 passes/sentence): 71.7% agreement (v9: 70.7%), 62.9% verb
form (v9: 61.7%), 60.0% articles (v9: 55.0%), 40.0% prepositions (v9: 38.2%),
29.3% verb tense (v9: 26.8%), 60.6% noun number (v9: 64.5%), and 41.8% word
form (v9: 44.8%), while leaving 93.3% of clean learner sentences unchanged
(v9: 91.7%).

v10 is a RoBERTa-large (355M, INT8 Core ML) edit tagger trained for 35,000
steps on real typing mistakes, real-word autocorrect slips, learner grammar
pairs, web corrections, and clean informal text, paired with a 49-feature
two-stage spelling ranker, US/UK dialect preservation, and dynamic in-place
pruning. It works with the system spell checker: for each doubtful word it
weighs the checker's guesses, keyboard/phonetic matches, and its own
predictions against the sentence. How it was trained is in
[scripts/training](scripts/training/README.md). Speed and memory have been
measured on a Mac (about 92–103 ms a sentence on idle hardware across 8.1–8.4
passes, 64.0 MiB peak), not yet on an iPhone.

Big Polish uses [Gemma 4 E4B](https://huggingface.co/google/gemma-4-E4B-it)
(Unsloth's Q4_K_M quantization) under the Gemma license, run with
[llama.cpp](https://github.com/ggml-org/llama.cpp).

The model starts from
[gotutiyan/gector-roberta-large-5k](https://huggingface.co/gotutiyan/gector-roberta-large-5k),
which its authors mark for non-commercial use. The code in this repository
is MIT; that restriction applies to the model file.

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
models) and downloads about 810 MB of models (Parakeet + 358 MB cleanup model).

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

[GECToR](https://huggingface.co/gotutiyan/gector-roberta-large-5k) ·
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Parakeet) ·
[WhisperKit](https://github.com/argmaxinc/WhisperKit) ·
the ⌘⇧1 fix panel follows [Fixit](https://github.com/ivanrvpereira/fixit) (MIT).

## License

MIT. See [LICENSE](LICENSE). The models and libraries above keep their own licenses.
