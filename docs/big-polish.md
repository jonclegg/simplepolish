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

Almost all the time is writing the answer: reading a 350-token prompt takes about
0.5 s. Answers mostly repeat the text, so the runner checks up to 12 tokens copied
from the prompt in one step ("prompt lookup"); for E4B that wrote 159 tokens in
90 steps. Qwen3.5 has recurrent layers that can't be rolled back, so it can't use
this. Copying the weights into the app's memory instead of memory-mapping them
was not faster.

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
Phone timings: run `BigPolishDeviceTests` on an iPhone.
