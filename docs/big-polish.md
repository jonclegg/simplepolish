# Big Polish: choosing the model

Big Polish is an optional, much larger cleanup model for iPhone. It also rewrites
awkward sentences, which the keyboard's own model (SimplePolish v10, an edit
tagger) can't do. It runs in the SimplePolish app, not the keyboard: a keyboard
can't hold a multi-gigabyte model. Once SimplePolish has been opened, it stays
running behind other apps for 30 minutes, the way dictation keyboards keep
their app alive, and the keyboard's Big Polish works in place: it hands the
text box's text to the running app and swaps the result in without leaving.
If the app isn't running, Big Polish opens it, and the keyboard swaps the
result in when you tap ◀ to go back.

It uses **Gemma 4 E4B** (Unsloth's Q4_K_M GGUF, 5.0 GB) through llama.cpp
b13468, with the prompt in [scripts/bigpolish/prompt.txt](../scripts/bigpolish/prompt.txt).

## Speed on an iPhone Air

Measured with `Tests/BigPolishDeviceTests.swift` on an iPhone Air (12 GB, iOS 27.2),
weights memory-mapped, after the first run had loaded them. iOS gives the app
about 6.1 GB, so models larger than that can only run memory-mapped.

| Model | File | 21-word message | 58-word paragraph | 135-word note | Load |
|---|---:|---:|---:|---:|---:|
| Gemma 4 12B | 7.1 GB | 7.2 s | 10.7 s | 33.3 s | 14 s |
| **Gemma 4 E4B** | 5.0 GB | **2.4 s** | **4.0 s** | **12.2 s** | 5 s |
| Qwen3.5 4B | 2.7 GB | 2.6 s | 5.4 s | 19.6 s | 3 s |

This table is from when the model was chosen. The next section made E4B faster.

## Making it faster

Same model, same prompt, same phone (iPhone Air, 2026-12-21), one run of
`BigPolishDeviceTests` each, with the model already loaded:

| Text | GPU before | GPU now | CPU before | CPU now |
|---|---:|---:|---:|---:|
| 21-word message | 2.80 s | **0.92 s** | 10.5 s | **6.5 s** |
| 58-word paragraph | 4.25 s | **1.61 s** | 18.7 s | **10.9 s** |
| 135-word note | 13.96 s | **5.70 s** | 44.2 s | **31.8 s** |

The GPU is used when the app is in front, the CPU behind another app. A hot
phone is much slower: with iOS reporting serious heat, the note took up to 21 s
on the GPU with the new code. Leave a few minutes between timing runs.

- **Guessing the next tokens from the text being corrected** (`AnswerGuesser`).
  The runner used to look for the answer's last three tokens in the prompt and
  copy what followed, so each edit cost it three single-token steps. It now
  keeps an edit-distance alignment between the answer and the text, so it
  finds its place again right after an edit. Replaying E4B's saved answers
  for 1,200 test sentences took about half the steps.
- **Seven guesses a step.** On a Mac GPU a step of 2 to 8 tokens takes 28 to
  34 ms and a step of 9 takes 55 ms. The phone was also fastest with 7 of 0, 3, 7 and 12.
- **No guesses on the CPU.** There every token costs about the same, so wrong
  guesses only add work: the paragraph took 11.8 s with none, 13.3 s with 3 and
  16.7 s with 7. Using 2, 3 or 6 threads instead of 4 gave no clear gain.
- **Reading the instructions once.** They are about 230 of a message's 266
  prompt tokens. The context now stays between requests and only the new text
  is read; the keyboard's warm-up reads the instructions ahead.

The answers are the model's own either way, but GPU rounding depends on how
many tokens are read together, so a near-tie can fall the other way. On a Mac,
the old and new code gave the same answer for 1,144 of 1,150 test sentences
(JFLEG, names and casual text), with the same scores on all three sets.

### The half-size model, not in the app yet

Gemma 4 E2B trained for this ([scripts/bigpolish/training](../scripts/bigpolish/training/README.md),
2.4 GB), timed in turn with E4B in the app on an iPhone Air on 2026-12-22. GPU
times are the middle of three runs; CPU times are one run, with the phone
slightly warm for E4B's.

| Text | GPU, E4B | GPU, half size | CPU, E4B | CPU, half size |
|---|---:|---:|---:|---:|
| 21-word message | 0.93 s | **0.30 s** | 3.46 s | **1.43 s** |
| 58-word paragraph | 1.48 s | **0.72 s** | 6.95 s | **3.17 s** |
| 135-word note | 4.60 s | **2.13 s** | 18.6 s | **8.3 s** |

### Smaller models that were not used

Google's quantization-aware versions (Unsloth's GGUFs), scored like the table
under Quality:

| Test | E4B now (5.0 GB) | E4B QAT Q4 (4.2 GB) | E4B QAT Q2 (3.2 GB) | E2B QAT Q4 (2.6 GB) |
|---|---:|---:|---:|---:|
| Awkward sentences (JFLEG GLEU) | 64.5 | 65.3 | 62.7 | 63.9 |
| Names kept exactly (of 103) | 102 | 101 | 102 | 102 |
| Phone typing fixed | 69.0% | 68.5% | 59.9% | 61.4% |
| Clean text left alone | 91.8% | 92.6% | 93.2% | 95.0% |
| Casual Reddit text left alone | 63.7% | 58.0% | 57.3% | 52.0% |

E4B QAT Q4 is the one to revisit: 0.77 s, 1.25 s and 4.69 s on the phone's GPU,
and 99.6% as many exactly right answers on the frozen sets. It writes out slang
more ("gonna" to "going to"), it was no faster on the CPU, and everyone would
have to download it again.

## Running in place

Measured on an iPhone Air with iOS 27.2:

- **Inside the keyboard: not possible.** iOS stops a keyboard at about 177 MB
  (the keyboard's own log shows about 163 MB free). Loading Gemma 4 E4B took the
  process from 44 MB to 225 MB, even with 16-token GPU batches, an 8-bit
  attention cache and no weight repacking, and a long answer reached 658 MB.
- **Behind another app, use the CPU.** In the iOS 27.2 benchmark an audio
  session kept the app running and the 58-word paragraph took 4.1 s on the GPU
  (3.7 s in front), against 19.8 s on the CPU. But a subsequent keyboard request
  with the foreground GPU model returned llama.cpp decode error -3. Audio
  keeps the process running without guaranteeing GPU access. The keyboard
  warm-up and background requests now load a CPU-only model, replacing any
  cached GPU model. Foreground requests switch back to the GPU.

So `BigPolishKeepAlive` plays silence, mixed with other audio, while the app is
in the background, notes a heartbeat in the App Group every second, and takes
requests the keyboard posts as a Darwin notification. The keyboard also posts a
warm-up as it appears, so the model (about 5 s to load) is ready by the time Big
Polish is tapped, and isn't held in memory when the keyboard isn't used. The
keep-alive pauses while Record uses the microphone, and stops after 30 minutes
without a Big Polish (the keyboard appearing doesn't count), unloading the
model; a run still going then is stopped and the keyboard told.
The keyboard gives up if the app's heartbeat stops mid-job, and when it gives
up for any reason it takes the job back, so the text never changes afterwards. The UI
tests `test6` (in place, SimplePolish never comes to the front) and `test6b`
(app not running: it opens, and the result goes in on the way back) cover both
paths in Safari.

## Quality

All models were run with llama.cpp on an AWS GPU over the same cases, greedy
decoding, through `scripts/bigpolish/evaluate.py`; scored with
`scripts/bigpolish/score.py`. v10 is the keyboard's model, run by
`scripts/run-english.swift`.

- **Awkward sentences:** JFLEG test set, 747 learner sentences with four fluent
  rewrites each (CC BY-NC-SA 4.0, downloaded by `build_jfleg.py`, not in Git),
  scored with GLEU. Leaving the text unchanged scores 40.6.
- **Names:** `scripts/bigpolish/names.json`, 103 sentences with names, brands
  and terms that look like misspellings or common words (Opus, Sonnet, Figma,
  kubectl, Siobhan, Tlaquepaque…), 42 of them with a typo elsewhere. A name
  counts as kept only if it comes back exactly, case included.
- **Spelling, grammar and casual text:** the frozen sets in `scripts/frozen`
  (grammar set built separately, not in Git). These count a sentence as right
  only when every word matches one expected answer, so a model that rewords
  more scores lower even when its rewrite is fine.

| Test | v10 (keyboard) | Gemma 4 12B | E4B, first prompt | **E4B, final prompt** | Qwen3.5 4B |
|---|---:|---:|---:|---:|---:|
| Awkward sentences (JFLEG GLEU) | 59.7 | 64.6 | 61.6 | **64.5** | 59.2 |
| Names kept exactly (of 103) | 100 | 102 | 101 | **102** | 99 |
| Sentences with names and typos fully fixed (of 42) | 38 | 42 | 39 | **42** | 37 |
| Wikipedia misspellings fixed | 94.0% | 95.7% | 87.8% | **94.0%** | 87.8% |
| TOEFL misspellings fixed | 95.4% | 92.4% | 85.4% | **89.8%** | 87.3% |
| Phone typing fixed | 75.1% | 70.5% | 62.8% | **69.0%** | 57.8% |
| Clean text left alone | 98.4% | 92.8% | 84.8% | **91.8%** | 81.2% |
| Casual Reddit text left alone | 94.3% | 60.7% | 41.3% | **63.7%** | 47.7% |
| Grammar: agreement | 71.7% | 47.5% | 34.3% | **56.6%** | 36.4% |
| Grammar: verb form | 62.9% | 41.3% | 32.3% | **52.7%** | 31.1% |

v10's grammar and spelling numbers are from its release notes; it wasn't rerun.
The one name every model changed is "Hubspot" to "HubSpot", the brand's own spelling.

The first prompt asked the model to reword awkward sentences; E4B took that as
licence to reword fine ones too ("loony" to "crazy", "doesn't" to "does not").
The final prompt asks for as few changes as possible and to leave correct
sentences alone, which lifted E4B to 12B's level on awkward sentences and names
and improved every grammar group. Qwen3.5 9B and Ministral 3 14B were dropped
before scoring: at 5.7 GB and 8.2 GB they can't be twice as fast as 12B.

## Names that change are caught in code

Even with the final prompt, E4B sometimes fills in what it "knows": "Layla is the
autor of Harry Potter" came back as "J.K. Rowling is the author of Harry Potter".
`BigPolish.changedNames` compares the names (capitalized words not starting a
sentence) on both sides; when the answer adds or drops one with no close
spelling on the other side, that piece is cleaned by the regular Polish (v10)
instead, and the app says so ("regular Polish cleaned that part instead"). On
E4B's 6,503 answers above it fires 52 times (0.8%), never on the names set; most
are real name changes ("Sardegna" to "Sardinia", "Kent Graa" to "Kent Grainger").
`scripts/bigpolish/name_check.py` is the same check in Python, for counting.
Case is ignored, because lowercasing a word capitalized by mistake ("so many
People") is a fix; a name merely lowercased ("Opus" to "opus") is not caught.

## Links, code and numbers are put back in code

The model reads a link or a file name as words, so it "corrects" `--no-verfy` to
`--no-verify`. `ProtectedText` looks for links, email addresses, paths, file
names, `user_name` and `userName` words, command options, codes with three
digits or more, and numbers of three digits or more. It lines the answer up with
the text word by word, and when an item comes back changed, it puts the
writer's version back in that place. Numbers are compared by value, so 1200 may
become 1,200 and a phone number may get its brackets. When one is missing and nothing in
the answer resembles it, the regular Polish cleans that piece instead.

| Links, numbers and code kept (of 20) | Before | With `ProtectedText` |
|---|---:|---:|
| Gemma 4 E4B (used now) | 14 | 19 |
| Half-size model | 18 | 20 |

These 20 texts were known when the rules were written; `ProtectedTextTests`
has others. On the 7,000 or so ordinary test texts it changes 3 of E4B's
answers and sends 1 to the regular Polish. It can't tell that `Referer`,
`lodahs-es`, a class name like `AcommodationServce`, a two-part path like
`src/compnents` or a file with an ending it doesn't know (`mian.go`) is meant to
be spelled that way, and it keeps a real typo in a link.

Long text goes to the model in pieces of whole lines up to 1,200 characters; a
longer line is split after sentence ends.

## Reproduce

```bash
python3 scripts/bigpolish/build_jfleg.py CASES/jfleg.json
cp scripts/bigpolish/names.json scripts/frozen/spelling-frozen.json scripts/frozen/informal-frozen.json CASES/
AWS_PROFILE=jclegg scripts/bigpolish/launch.sh RUN 3 CASES \
  gemma4-e4b=https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/resolve/main/gemma-4-E4B-it-Q4_K_M.gguf
aws s3 sync s3://simplepolish-training-us-east-1-ACCOUNT/bigpolish/RUN/out/gemma4-e4b OUT/gemma4-e4b
python3 scripts/bigpolish/score.py CASES OUT/gemma4-e4b
```

The box is a Spot GPU that powers itself off when done or at its deadline.
Phone timings: run `BigPolishDeviceTests` on an iPhone. `scripts/bigpolish/benchmark.sh`
times the app's own code on a Mac and saves its answers for `score.py`.
