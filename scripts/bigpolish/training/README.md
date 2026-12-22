# Half-size Big Polish

Gemma 4 E2B fine-tuned to correct text, to replace Gemma 4 E4B in Big Polish.
Trained on 2026-12-22. **The app doesn't use it yet.**

- **Size:** 2,432,022,592 bytes, 48.9% of E4B's 4,977,171,584.
- **SHA-256:** `71f2e557dd53927afe40c9a40f88addbc3eef23a7f53c8cdbb89c50393960d7d`
- **Where:** `s3://simplepolish-training-us-east-1-ACCOUNT/half/half-1/run1/model-q40.gguf` (private), with the adapter in `checkpoint/`.

## Results

The goal, set before training, was at least 95% of E4B on every task. These
are the final test sets, scored once after the model and its format were
chosen on the tuning sets.

| Test | E4B now | Half size | Share of E4B |
|---|---:|---:|---:|
| Awkward sentences (JFLEG GLEU; unchanged text scores 40.6) | 64.5 | 63.3 | 98% |
| Names kept exactly (of 103) | 102 | 103 | 101% |
| Sentences with names and typos fully fixed (of 42) | 42 | 41 | 98% |
| Phone typing fixed (of 1,168) | 806 | 876 | 109% |
| Badly wrong words fixed (of 362) | 97 | 126 | 130% |
| Wikipedia misspellings fixed (of 352) | 331 | 337 | 102% |
| TOEFL misspellings fixed (of 410) | 368 | 388 | 105% |
| Clean text left alone (of 500) | 459 | 486 | 106% |
| Casual Reddit text left alone (of 300) | 191 | 285 | 149% |
| Learner grammar mistakes fixed (of 1,668) | 680 | 850 | 125% |
| Clean learner sentences left alone (of 600) | 401 | 541 | 135% |
| Sentences right inside six-sentence texts (of 1,200) | 786 | 873 | 111% |

With punctuation and capitals counted too, exactly right answers on the
spelling, grammar and casual sets went from 2,974 to 4,019 of 5,653.

On a Mac GPU, through the app's own runner, it took 3.5 s where E4B took 8.4 s
(20 sentences) and 10.7 s where E4B took 24.6 s (12 paragraphs). It has not
been timed on an iPhone.

## What to know before using it

- **The tests favour it.** The phone and learner tests come from the same
  studies as some of its training data (different sentences), so it has learned
  their style of correction. JFLEG and the names set are independent of the
  training data, and there the two models are about level.
- **It rewords less.** It returned 166 of 747 awkward sentences unchanged; E4B
  returned 89, and people about 102. "The reason why I am writing to you is because of that
  I want to…" came back only partly fixed.
- **It keeps filler words** ("um", "uh") that E4B removes, and follows the
  writer's own commas where E4B adds more.
- **It changed a URL** in one check (`/setings` to `/settings`). E4B didn't.
- **Licence:** its training data includes the FCE and W&I+LOCNESS learner
  corpora, which are for non-commercial research use, as v10's does.

## How it was made

`prepare.py` mixes 227,000 sentences: phone typing (58,000), Stack Exchange
(46,000), learner essays (41,000), Tatoeba (30,000), casual Reddit text
(19,000), web corrections (18,000) and autocorrect slips (15,000). Nearly half
are joined into texts of two to eight sentences. Every sentence of the tuning
and final sets is kept out. The model is told one line, `prompt.txt`, instead
of the app's 230-token instructions, and gets the text without `<text>` tags.

`train.py` trains a rank-32 LoRA on Google's quantization-aware checkpoint for
one pass (5,608 steps). `package.sh` stores the weights in 4 bits and
E2B's per-layer lookup table, half of the file, in 3.

Cost: about $2.50 (estimated) of AWS Spot time.

## Run it again

```bash
python3 scripts/bigpolish/training/prepare.py DATA CASES OUT
STORE=s3://simplepolish-training-us-east-1-ACCOUNT/half/RUN
cd scripts/bigpolish
aws s3 cp OUT/train.jsonl $STORE/data/ && aws s3 sync OUT/tuning $STORE/data/tuning
for file in training/train.py training/package.sh evaluate.py score.py prompt.txt; do aws s3 cp $file $STORE/code/; done
aws s3 cp training/prompt.txt $STORE/code/training-prompt.txt
aws s3 sync training/jobs $STORE/jobs
training/launch.sh RUN 5
```

The box runs the jobs in order, copies their logs to `STORE/logs`, and powers
off after 25 idle minutes or at the deadline. If Spot reclaims it, run
`launch.sh` again.
