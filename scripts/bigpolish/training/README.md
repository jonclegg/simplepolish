# Half-size Big Polish

Gemma 4 E2B fine-tuned to correct text, to replace Gemma 4 E4B in Big Polish.
Trained on 2026-12-22. **The app doesn't use it yet.**

- **Size:** 2,432,022,592 bytes, 48.9% of E4B's 4,977,171,584.
- **SHA-256:** `71f2e557dd53927afe40c9a40f88addbc3eef23a7f53c8cdbb89c50393960d7d`
- **Where:** `s3://simplepolish-training-us-east-1-ACCOUNT/half/half-1/run1/model-q40.gguf` (private), with the adapter in `checkpoint/`.

## Results

**It is clearly worse than E4B on real awkward text**, which the tests below
missed. On 150 awkward Stack Exchange posts, tested after this model was
finished, blind judges (Gemma 4 26B and Qwen3.6 35B) preferred E4B on 113 and
123 and this model on 3 and 5. It left 68 unchanged, E4B 7, and often left plain
mistakes ("why they even hold them?"). So it did not reach the goal for
rewording, whatever its JFLEG score suggests. Don't replace E4B with it.

The goal, set before training, was at least 95% of E4B on every task. These
are the final test sets, scored once after the model and its format were
chosen on the tuning sets.

| Test | E4B now | Half size | Share of E4B |
|---|---:|---:|---:|
| Awkward sentences (JFLEG GLEU; unchanged text scores 40.5) | 64.4 | 63.3 | 98% |
| Names kept exactly (of 103) | 102 | 103 | 101% |
| Sentences with names and typos fully fixed (of 42) | 42 | 41 | 98% |
| Phone typing fixed (of 1,136) | 775 | 846 | 109% |
| Badly wrong words fixed (of 359) | 97 | 124 | 128% |
| Wikipedia misspellings fixed (of 351) | 330 | 336 | 102% |
| TOEFL misspellings fixed (of 409) | 367 | 387 | 105% |
| Clean text left alone (of 499) | 458 | 485 | 106% |
| Casual Reddit text left alone (of 260) | 164 | 245 | 149% |
| Learner grammar mistakes fixed (of 1,662) | 676 | 846 | 125% |
| Clean learner sentences left alone (of 593) | 395 | 534 | 135% |
| Sentences right inside six-sentence texts (of 1,110) | 719 | 800 | 111% |

**Some test sentences were in the training data.** `prepare.py` compared whole
texts, so it missed test sentences inside longer training texts: 40 of the 300
casual ones, 46 of 3,085 spelling, 13 of 2,268 grammar and 7 of 747 awkward
ones. Most, outside the casual set, are stock phrases such as "We can use it."
The table leaves those cases out; with them, every share is within two points
of the one shown. The tuning sets had the same leak (39 of 300 casual).
`prepare.py` now looks inside texts too, but the model was not trained again.

The six-sentence texts reuse sentences from the other sets, so they are not
independent evidence.

With punctuation and capitals counted too (plain string equality, on the full
spelling, grammar and casual sets), exactly right answers went from 2,972 to
4,018 of 5,653.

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
are joined into texts of two to eight sentences. Tuning and
final sentences are kept out, apart from the leak described above. The model is told one line, `prompt.txt`, instead
of the app's 230-token instructions, and gets the text without `<text>` tags.

`train.py` trains a rank-32 LoRA on Google's quantization-aware checkpoint for
one pass (5,608 steps). `package.sh` stores the weights in 4 bits and
E2B's per-layer lookup table, half of the file, in 3.

Cost: about $2.50 (estimated) of AWS Spot time.

## Run it again

```bash
export AWS_PROFILE=jclegg OUT=/absolute/path
python3 scripts/bigpolish/training/prepare.py DATA CASES $OUT
STORE=s3://simplepolish-training-us-east-1-ACCOUNT/half/RUN
cd scripts/bigpolish
aws s3 cp $OUT/train.jsonl $STORE/data/ && aws s3 sync $OUT/tuning $STORE/data/tuning
for file in training/train.py training/package.sh evaluate.py score.py prompt.txt; do aws s3 cp $file $STORE/code/; done
aws s3 cp training/prompt.txt $STORE/code/training-prompt.txt
aws s3 sync training/jobs $STORE/jobs
training/launch.sh RUN 5
```

The final cases, including the six-sentence texts, are in `half/half-1/data/final`
in the same bucket. Copy them to `$STORE/data/final` only for the final test.

The box runs the jobs in order, copies their logs to `STORE/logs`, and powers
off after 25 idle minutes or at the deadline. If Spot reclaims it, run
`launch.sh` again.
