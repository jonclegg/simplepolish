# Half-size Big Polish

Gemma 4 E2B fine-tuned to correct text, to replace Gemma 4 E4B in Big Polish.
Trained on 2026-12-22. **The app doesn't use it yet.**

- **Size:** 2,432,022,592 bytes, 48.9% of E4B's 4,977,171,584.
- **SHA-256:** `eaabad7629165327b455cabd63f205889847123e13a87adeecaee8911e74cdb1`
- **Where:** `s3://simplepolish-training-us-east-1-ACCOUNT/half/distill-1/topup/model-q40.gguf` (private).

This is the second model. The first (`half/half-1`) scored well on the tests
of the time but left most awkward text alone: on the 250 posts below it won 3
comparisons with E4B and lost 177. This one learned rewording from a larger
model, and uses no non-commercial training data.

## Results

**Rewording:** 250 awkward Stack Exchange posts, none of them in the training
data.
Qwen3.6 35B, not told whose answer was whose and asked twice with the order
swapped, preferred this model on 69 and E4B on 64; 117 were ties or identical.

| Final test | E4B now | Half size | Share of E4B |
|---|---:|---:|---:|
| Awkward sentences (JFLEG GLEU; unchanged text scores 40.6) | 64.5 | 61.3 | 95% |
| Dictation: fillers gone, words kept (of 16) | 8 | 16 | 200% |
| Links, numbers and code kept (of 20) | 14 | 18 | 129% |
| Names kept exactly (of 103) | 102 | 102 | 100% |
| Sentences with names and typos fully fixed (of 42) | 42 | 41 | 98% |
| Phone typing fixed (of 1,168) | 806 | 879 | 109% |
| Badly wrong words fixed (of 362) | 97 | 125 | 129% |
| Wikipedia misspellings fixed (of 352) | 331 | 334 | 101% |
| TOEFL misspellings fixed (of 410) | 368 | 388 | 105% |
| Clean text left alone (of 500) | 459 | 489 | 107% |
| Casual Reddit text left alone (of 300) | 191 | 282 | 148% |
| Clean learner sentences left alone (of 600) | 401 | 530 | 132% |
| Learner grammar mistakes fixed (of 1,668) | 680 | 669 | 98% |
| of which articles (of 400) | 177 | 162 | 92% |
| of which prepositions (of 400) | 128 | 117 | 91% |
| of which word forms (of 201) | 96 | 84 | 88% |
| Sentences right inside six-sentence texts (of 1,200) | 786 | 815 | 104% |

## What to know before using it

- **Three kinds of grammar mistake are below 95% of E4B:** articles,
  prepositions and word forms. The first model did better on them because it
  learned from the learner essays this one leaves out.
- **It sometimes obeys a request instead of correcting it:** 3 of 32 in
  `tests/requests.txt`, E4B 5. Some final answers were read before the top-up
  that improved this, so that result, and the links one, are slightly favoured.
- **It still changes some links and code** (`--no-verfy` to `--no-verify`).
  Training can't guarantee this; the app should put them back.
- It changed the name "opus", typed in lower case, to "Oops".
- The dictation and links tests are small and written by hand.
- It hasn't been timed on an iPhone. It has the size and design of the first
  model, which was about 2.3 times as fast as E4B on a Mac.
- **Credit:** the training data includes CC BY-SA 4.0 text (Stack Exchange),
  CC BY 4.0 (phone typing, C4_200M) and CC BY 2.0 FR (Tatoeba), whose terms ask
  for credit. Get advice on share-alike before selling anything built on it.

## How it was made

1. `edits.py` collects 55,000 real corrections that people made to other
   people's Stack Exchange posts. Whole posts are set aside for the tests, and
   `build_tests.py` makes those from them and from `tests/`.
2. `teacher_inputs.py` picks 20,000 of the texts, some made to look dictated;
   15,058 were used. Gemma 4 26B corrects them (`teacher-prompt.txt`) and
   `teacher_filter.py` keeps 13,525, dropping answers that change a number or a
   negative, change a name beyond a close spelling, or stray too far. The filter
   missed some names in a run of capitalised words; that is fixed now. Qwen3.6 35B was the other candidate;
   judges slightly preferred it, but it changed more than it needed to.
3. `prepare.py` mixes them with phone typing, Stack Exchange, Tatoeba, casual
   Reddit text, web corrections, autocorrect slips, fillers, and links and code
   to leave alone. No whole test text is in the mix. Some single sentences from
   inside longer test texts were: 26 sentences of the 250 posts, mostly stock
   phrases such as "What should I do", and about 3 posts share something
   distinctive. `prepare.py` now holds out those of six words or more too,
   which would have removed 5 of the 160,154 training texts. Two trials on a fifth of the data chose three copies
   of the teacher's examples over one.
4. `train.py` trains a rank-32 LoRA on Google's quantization-aware checkpoint
   for 7,128 steps, then 683 more at a quarter of the learning rate on
   `topup.py`'s requests to correct and not obey. **639 of those 4,000 requests
   had a mistake in the "right" answer**, such as "the capital of australia" or
   a question ending in a full stop. `topup.py` is fixed; this model was trained
   before the fix.
5. `package.sh` stores the weights in 4 bits and E2B's per-layer lookup table,
   half of the file, in 3.

The model is told one line, `prompt.txt`, instead of the app's 230-token
instructions, and gets the text without `<text>` tags.

Cost: about $7 (estimated) of AWS Spot time, and $2.50 for the first model.

## Run it again

EDITS holds the Stack Exchange archives' `PostHistory.xml` files. DATA is
described in `prepare.py`. HELD holds every tuning and final case file, named
`new-final-awkward.json` and so on; a copy is in `half/distill-1/data-source/held` in the bucket, beside the teacher's
answers. Use absolute paths.

```bash
export AWS_PROFILE=jclegg STORE=s3://simplepolish-training-us-east-1-ACCOUNT/half/RUN
cd scripts/bigpolish/training
python3 edits.py EDITS OUT && python3 build_tests.py OUT OUT/tests
for part in tuning final; do for file in OUT/tests/$part/*.json; do cp $file HELD/new-$part-$(basename $file); done; done
mkdir -p FINAL_CASES && for file in HELD/*-final-*.json; do cp $file FINAL_CASES/${file##*-final-}; done
python3 teacher_inputs.py OUT DATA HELD OUT/teach.json
aws s3 cp OUT/teach.json $STORE/data/
for file in *.py *.sh teacher-prompt.txt ../evaluate.py ../score.py ../prompt.txt; do aws s3 cp $file $STORE/code/; done
aws s3 cp prompt.txt $STORE/code/training-prompt.txt
aws s3 cp jobs/1-setup.sh $STORE/jobs/ && aws s3 cp jobs/2-teach.sh $STORE/jobs/
./launch.sh RUN 7
# When job 2 is done:
aws s3 cp $STORE/taught/teach.json OUT/taught.json
python3 teacher_filter.py OUT/teach.json OUT/taught.json OUT/teacher.json
python3 prepare.py DATA HELD OUT/teacher.json OUT/full.jsonl --teacher-copies 3 --fraction 0.85
python3 topup.py OUT/full.jsonl OUT/topup.jsonl
aws s3 cp OUT/full.jsonl $STORE/data/ && aws s3 cp OUT/topup.jsonl $STORE/data/
aws s3 sync FINAL_CASES $STORE/data/final
aws s3 cp jobs/3-train.sh $STORE/jobs/ && aws s3 cp jobs/4-score.sh $STORE/jobs/
```

The box runs the jobs in order, copies their logs to `STORE/logs`, and powers
off after 25 idle minutes or at the deadline. If Spot reclaims it, run
`launch.sh` again; `TYPES="g6.4xlarge g6.xlarge"` tries other sizes. The files
in `jobs/` are tidied versions of the jobs that ran and were not rerun. The
fixes named above were made after training, so the data comes out slightly
different.
