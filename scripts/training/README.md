# Training pairs for the correction model

Step 1 of `docs/correction-model-design.md`. These scripts write pairs of a
clean text and the same text with mistakes put in: misspellings, grammar
mistakes, and missing capitals and punctuation. Nothing here trains a model
and none of the output is committed: it is rebuilt from public downloads in
about eight minutes on a Mac.

## Build

With the downloads from `scripts/frozen/README.md` in one folder, plus:

- Tatoeba's full English file (`eng_sentences.tsv.bz2`, CC BY 2.0 FR) in
  `tatoeba-full/`.
- The ITE archive's `ITE_words/ac_words_en.csv` in `ite/`.
- `Posts.xml` and `Comments.xml` from five Stack Exchange archives at
  https://archive.org/download/stackexchange (CC BY-SA 4.0), each in
  `stackexchange/SITE/`: cooking, interpersonal, softwareengineering, travel
  and workplace.

```sh
python3 scripts/training/typo_tables.py DATA_DIRECTORY TABLES_DIRECTORY
python3 scripts/training/stack_exchange.py DATA_DIRECTORY
python3 scripts/training/generate.py DATA_DIRECTORY TABLES_DIRECTORY pairs.jsonl
python3 scripts/training/check.py pairs.jsonl
```

The same inputs give the same file. With the downloads of 2026-12-14 that is
6,669,985 pairs (1.62 GB), 31.0% of them left clean.

## Where the clean text comes from

| Source | Pairs | What it is |
| --- | --- | --- |
| Tatoeba | 3,762,546 | Short proofread sentences written for language learners. Each is used twice, with mistakes chosen separately each time. |
| Stack Exchange | 2,907,439 | One to three neighbouring sentences from posts and comments that other people voted up, about cooking, travel, work, relationships and software. Long, technical and casual writing. |

`stack_exchange.py` leaves out code, quotations and links and keeps
3,760,302 sentences. Those posts have their own misspellings, so
`generate.py` skips any text containing a known wrong spelling (219,399
texts), so that a misspelling is never the answer the model is trained
toward.

## Where the misspellings come from

`typo_tables.py` collects 113,068 distinct real mistakes with how often each
happened: what people typed on phones before autocorrect, what was still
wrong when they submitted the sentence, Wikipedia's common misspellings and
TOEFL-Spell. It also measures how many slips a wrong word has and of which
kinds. On phones before autocorrect, 79% of wrong words have one slip and
7% have three or more; 58% of the slips are a neighbouring key and 31%
are a dropped letter. Words more than half wrong are left out of the table
because most are skipped or reworded, so the true share of badly wrong
words is higher.

`generate.py` puts up to three misspellings into a text, and at most one
for every five words so a short text stays readable. There are four kinds:

| Kind | Mistakes | What it is |
| --- | --- | --- |
| real | 1,883,402 | A mistake someone really made on that word. |
| slips | 2,065,999 | One to five slips at the measured rates. |
| autocorrect | 485,147 | A different real word that starts the same way, as a phone substitutes for a badly typed one. |
| disaster | 382,555 | A longer word spelled by ear and typed carelessly, three to six slips at once. |

Names and rare words are never changed, because nobody can know how a
stranger's name is spelled and the model shouldn't guess. A recorded
"mistake" that is only a different form of the same word ("likes" for
"liked") is left out, and none is invented: that is a different sentence,
not a typing mistake. A sentence's first word is left alone when it is
mostly used as a name ("Mark", "Rose").

## Other mistakes

A word is changed only where the result is wrong whatever the writer meant.
"The dogs ran" is never turned into "The dog ran", because both are correct
and the model would learn to change correct text.

| Kind | Mistakes | Example |
| --- | --- | --- |
| confusable | 591,801 | "there" for "their", "should of" for "should have" |
| agreement | 376,920 | "he walk", "they was", "two dog", "a dogs" |
| verb form | 128,578 | "can works", "have went", "is go" |
| article | 68,817 | "a" for "an" |
| missing word | 110,763 | "want go", "he going", "is good idea", "a lot people" |
| missing space | 319,043 | "alot", but never "cannot" or "anytime" |
| doubled word | 134,523 | "the the", but never "had had" or "that that" |
| no final punctuation | 672,299 | |
| lowercase start | 462,976 | |
| all lowercase | 260,748 | |
| no apostrophes | 151,582 | "dont", "Im" |
| no comma | 101,426 | |
| lowercase i | 58,887 | |
| lowercase name | 42,016 | "london" |
| run-on | 41,064 | two sentences joined with no full stop |

These are made by rule, not taken from real writing. No collection of real
grammar mistakes was found with a licence that allows this use.

## Nothing from the test set

Phone sentences in `scripts/frozen/held-out-sentences.txt` are skipped,
along with every mistake made while typing them. No misspelling is kept or
invented for a word in `held-out-words.txt`. Sentences in the frozen set
are not used as clean text.

## How close the misspellings are to real ones

`check.py` compares generated misspellings with the real phone mistakes in
the frozen set, which the generator never saw:

| | Generated | Real phone |
| --- | --- | --- |
| One slip | 65.0% | 71.8% |
| Two slips | 18.0% | 7.6% |
| Three or more slips | 17.0% | 20.6% |
| Neighbouring key | 32.6% | 32.3% |
| Dropped letter | 27.9% | 31.1% |
| Extra letter | 16.7% | 17.5% |
| Doubled letter | 1.4% | 1.9% |
| Two letters swapped | 2.0% | 2.9% |
| Other letter | 19.4% | 14.3% |
| Typed word is a real word | 23.5% | 31.6% |

The kinds of slip match within a few points. Generated text has too many
two-slip words and too few badly wrong ones.

## Training

Step 2 of the design. `train.py` trains RoBERTa-base to give every word a
tag (keep, delete, append, change case or verb form, or the new `$SPELL`),
and at a `$SPELL` word to name the word that was meant. `launch.sh` runs it
on one spot GPU machine in AWS:

```sh
AWS_PROFILE=... scripts/training/launch.sh REGION RUN_NAME HOURS pairs.jsonl verb-form-vocab.txt grammar-rows.jsonl --init gector --steps 60000
```

- Nothing is kept only on the machine. The run saves its state to S3 every
  ten minutes and when AWS gives its two-minute notice, and a replacement
  machine carries on from the last save. The most that can be lost is ten
  minutes of training.
- The fleet takes whichever of g6, g5 and g4dn (xlarge or 2xlarge) is
  cheapest with capacity, and ends itself and its machine after HOURS.
- Every 5,000 steps the model alone, with no spell checker and no rules,
  is scored on the frozen test set. The scores go to `results/` in S3.
- `--init gector` starts from the tagger inside v6, which is marked
  non-commercial. `--init roberta-base` starts from the MIT-licensed model
  and learns its grammar from these pairs only.

With one tag per word, the tags reproduce the clean text in one pass for
93% of a sample of 3,202 changed pairs; the rest need a second pass. 97%
of the words meant are a single vocabulary entry the model can name
directly. Pairs with a missing space are skipped, because no single tag
splits a word in two; the existing rules keep handling those and missing
apostrophes.

## Limits

- The grammar mistakes follow a short list of rules. They cover what the
  rules name and nothing else, and nothing measures how close they are to
  mistakes people make. The frozen test set has no grammar group yet.
- The rules still make a small share of changes that leave a correct
  sentence, where a rule's guess about the grammar is wrong.
- Wrong prepositions, wrong tenses and word order are left out because the
  changed sentence is usually still correct.
- The real phone mistakes come from people copying short emails and news
  lines in 2019 and 2020, not from their own messages.
- Stack Exchange text skews toward careful writers explaining things. It
  has little of the short, chatty text people send from a phone.
- Tatoeba's full file is CC BY 2.0 FR, Stack Exchange is CC BY-SA 4.0 and
  the typo table mixes CC BY and CC BY-SA sources. A model trained on them
  needs attribution; whether share-alike reaches a trained model is
  unsettled.

## Put trained weights in the app

`export_coreml.py` turns the weights `train.py` saves, and the scoring
network `ranker_experiment.py fit` writes for them, into the bundle the app
loads. It then compares the exported model with PyTorch on 200 tuning-set
sentences. It needs `coremltools` beside the training packages, and an
unpacked earlier bundle for the tokenizer, word list and verb table (the v6
archive, `aa extract -i simplepolish-edittagger-v6.aar -d v6-bundle`).

```sh
python3 scripts/training/export_coreml.py WEIGHTS.pt OUTPUT_DIRECTORY --assets v6-bundle --ranker RANKER.json
```

It writes `simplepolish-edittagger-v7-compiled/` (what the commands below
and the simulator load), `simplepolish-edittagger-v7/` and
`simplepolish-edittagger-v7.aar` (what the app downloads), and prints the
archive's byte count and SHA-256 for `Shared/CleanupPrompt.swift`. The
weights are stored in 8 bits; `--float16` keeps 16 (a bundle of 249 MB in
place of 164 MB).

Check the app's code against Python on the tuning set, on a Mac. APPLE.json
is the file of spell-checker guesses `combine.py features` read, and
PYTHON_CANDIDATES.json the fifth argument of `ranker_experiment.py score`:

```sh
swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
BUNDLE=OUTPUT_DIRECTORY/simplepolish-edittagger-v7-compiled
# The spelling stage alone, with the guesses Python used. Also prints milliseconds and model passes a sentence.
/tmp/run-english $BUNDLE scripts/frozen/spelling-tuning.json /tmp/spelling.json --spelling-only --reference --apple APPLE.json
python3 scripts/frozen/score.py /tmp/spelling.json --cases scripts/frozen/spelling-tuning.json
# Every candidate's numbers and score for the first 300 cases, to compare with PYTHON_CANDIDATES.json.
/tmp/run-english $BUNDLE scripts/frozen/spelling-tuning.json /tmp/spelling.json --spelling-only --reference --apple APPLE.json --candidates /tmp/candidates.json
# The whole pipeline, as the keyboard runs it, asking this Mac's spell checker.
/tmp/run-english $BUNDLE scripts/frozen/spelling-tuning.json /tmp/outputs.json
python3 scripts/frozen/score.py /tmp/outputs.json --cases scripts/frozen/spelling-tuning.json
```

`--reference` leaves out the app's rules that the Python reference lacks
(see `docs/spelling.md`), so the outputs should match
`ranker_experiment.py` without the model's other tags almost word for word.
The app applies its own apostrophe rule where Python has
`with_apostrophes`, and orders nearby words alphabetically where Python
has the order of a set, which changes from run to run.

The hand-written sets, which no model or network is fitted to:

```sh
swiftc -O -whole-module-optimization Shared/*.swift scripts/evaluate-english.swift -o /tmp/evaluate-english
for suite in scripts/{spelling-development,english-development,sentence-endings,context-spelling}.json scripts/benchmarks/*.json; do
    /tmp/evaluate-english $BUNDLE "$suite"
done
```

To use the bundle in the iOS Simulator, build and install the app, then copy
the compiled folder into the app group as `simplepolish-edittagger-v7`:

```sh
GROUP=$(xcrun simctl get_app_container DEVICE com.jonclegg.SimplePolish groups | cut -f2)
mkdir -p "$GROUP/cleanup-model"
rm -rf "$GROUP/cleanup-model/simplepolish-edittagger-v7"
cp -R $BUNDLE "$GROUP/cleanup-model/simplepolish-edittagger-v7"
```

On a Mac the app reads
`~/Library/Application Support/SimplePolish/Models/cleanup/simplepolish-edittagger-v7`.
