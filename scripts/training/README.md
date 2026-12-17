# Training pairs for the correction model

These scripts write pairs of a clean text and the same text with mistakes
put in (misspellings, grammar mistakes, and missing capitals and
punctuation), train the correction model on them, and fit the step that
decides each correction. None of the generated data is committed: the pairs
are rebuilt from public downloads in about fifteen minutes on a Mac.

Python packages: `torch`, `transformers` 4.57, `safetensors`,
`huggingface_hub` and `numpy` for training and the decision step;
`coremltools` for the export.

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

These are made by rule, not taken from real writing. For real grammar
mistakes and web corrections, see **Grammar and informal data** below.

## Grammar and informal data

Three extra training sources complement the generated pairs:

| Source | Script / file | What it is | Licence |
| --- | --- | --- | --- |
| FCE, W&I+LOCNESS | `scripts/frozen/build_grammar.py` → `grammar-pairs.jsonl`, `grammar-{fitting,tuning,frozen}.json` | Real learner essays and corrections, split into training pairs and one-mistake evaluation sets (never committed to git). | Non-commercial / research only (cannot be redistributed) |
| [C4_200M](https://huggingface.co/datasets/liweili/c4_200m) | `scripts/training/c4_pairs.py` → `c4-pairs.jsonl` | Small grammar and spelling corrections from web text (465,836 kept from 3M lines; 294 slang-removal pairs dropped before training). | CC BY 4.0 |
| [GoEmotions](https://github.com/google-research/google-research/tree/master/goemotions) | `scripts/frozen/build_informal.py` → `informal-{fitting,tuning,frozen}.json`, `--training-out informal-pairs.jsonl` | Clean informal Reddit sentences containing everyday slang (`lol`, `tbh`, `gonna`, `kinda`, `dude`, `nah`, etc.) so the model and ranker learn not to rewrite casual wording. | Apache 2.0 |

`launch.sh` uploads `grammar-pairs.jsonl`, `c4-pairs.jsonl`, and
`informal-pairs.jsonl` from `GRAMMAR_DATA` when set. In `train.py`, each
batch mixes 60% spelling/clean `pairs.jsonl`, 14% learner pairs, 10%
oversampled generated grammar pairs, 8% filtered C4 web corrections, 6%
v6 grammar rows, and 2% clean disjoint informal sentences, with
`CLOSE_SPELLING = 0.38` so badly mangled typos are taught as `$SPELL`.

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

## Three held-out sets

`scripts/frozen/build.py` makes three sets the same way, each from its own
fifth of the words and phone sentences. Training uses none of them.

| Set | File | Used for |
| --- | --- | --- |
| frozen | `spelling-frozen.json` | Scored only. Nothing is chosen by looking at it. |
| tuning | `spelling-tuning.json` | Choosing settings and watching training runs. |
| fitting | `spelling-fitting.json` | Fitting the decision step. |

Wrong spellings of held-out words still occur in the Stack Exchange text.
`typo_tables.py` lists them in `listed-misspellings.txt` and `generate.py`
drops any text containing one, so a test misspelling is never shown to the
model as correct text. The pairs themselves are never used.

`phone_pairs.py` adds sentences people really typed on phones (the ITE
study's attempts at sentences outside the three sets). They are mixed in
eight times over, about 5% of the training pairs.

## The decision step

The model alone replaces a flagged word with a word that fits the sentence
but is often not what was typed. `combine.py` and `ranker_experiment.py`
decide each replacement from more evidence:

1. A word is looked at when the model tags it `$SPELL`, gives it at least
   a 3% chance of that tag, or Apple's spell checker flags it
   (`apple-guesses.swift` collects Apple's guesses).
2. Its candidates are Apple's guesses, the model's 100 likeliest words,
   dictionary words within two letter changes, QWERTY-nearby words,
   four-letter-prefix matches for longer words, phonetic matches, and
   common contractions close on a QWERTY keyboard.
3. Each candidate gets 49 numbers: the model's score for it, how alike it
   and the typed word are (sequence ratio, shared ends, raw and
   length-normalized QWERTY keyboard distance, matching consonant sound),
   Apple's rank, how common each word is, how well it fits when the typed
   word is blanked out, whether the model still sees a mistake when the
   candidate is put in the sentence (up to 8 candidates during candidate
   dumps; dynamically pruned to 0, 1 with fallback, or up to 4 at runtime),
   and inflection-suffix, hyphenation, lexicon-without-Apple, US/UK dialect,
   and proper-noun cues.
4. A small network (49 numbers to 24 to 1, five copies averaged) scores
   each candidate. The best one replaces the typed word if it beats a bar.

`scripts/training/fit_ranker.py` fits this network directly on the candidate
vectors dumped by the app's own Swift binary (`run-english --spelling-only
--candidates ... --every-case`) across `spelling-fitting.json`,
`grammar-fitting.json`, and `informal-fitting.json`, and selects the bar on
the tuning sets (`spelling-tuning.json`, `grammar-tuning.json`,
`informal-tuning.json`). `ranker_experiment.py` is the earlier Python
reference for the first 40 numbers; the app's `SpellingDecision.swift`
computes all 49 numbers.

```sh
swiftc -O scripts/training/apple-guesses.swift -o apple-guesses
for name in fitting tuning; do
  ./apple-guesses scripts/frozen/spelling-$name.json apple-$name.json
  python3 scripts/training/combine.py features WORK WEIGHTS.pt scripts/frozen/spelling-$name.json apple-$name.json $name.pickle LEXICON.tsv
done
NETS=3 KEPT='{"unchanged":0.96,"phone-unchanged":0.955}' \
  python3 scripts/training/ranker_experiment.py fit2 fitting.pickle,tuning.pickle tuning.pickle RANKER.json 16 100
```

`WORK` holds `verb-form-vocab.txt` (from
[grammarly/gector](https://github.com/grammarly/gector), `data/verb-form-vocab.txt`)
and a clone of [gotutiyan/gector](https://github.com/gotutiyan/gector) in
`gector-repo/`. `LEXICON.tsv` is `lexicon.tsv` from a model bundle. `fit2`
fits on its first argument and chooses the bar on its second; the two
limits are the least share of each clean tuning group to leave unchanged.
`launch.sh` also takes a `grammar-rows.jsonl` of ready-made tag rows from
v6's training; an empty file trains on the pairs alone.

## Limits

- The rule-made grammar mistakes in `pairs.jsonl` follow a short list of
  rules; real learner grammar coverage comes from the non-commercial FCE
  and W&I+LOCNESS corpora (`scripts/frozen/build_grammar.py`) and CC BY 4.0
  C4_200M web corrections (`scripts/training/c4_pairs.py`).
- The rules still make a small share of changes that leave a correct
  sentence, where a rule's guess about the grammar is wrong.
- Wrong prepositions, wrong tenses and word order are left out of the
  synthetic generator because the changed sentence is usually still correct.
- The real phone mistakes come from people copying short emails and news
  lines in 2019 and 2020, not from their own messages.
- Stack Exchange text skews toward careful writers explaining things. It
  has little of the short, chatty text people send from a phone.
- Tatoeba's full file is CC BY 2.0 FR, Stack Exchange is CC BY-SA 4.0 and
  the typo table mixes CC BY and CC BY-SA sources. A model trained on them
  needs attribution; whether share-alike reaches a trained model is
  unsettled.

## Put trained weights in the app

Two commands: export, then evaluate. Both run on a Mac.

```sh
python3 scripts/training/export_coreml.py WEIGHTS.pt OUTPUT_DIRECTORY --assets v8-bundle --ranker RANKER.json
scripts/evaluate-bundle.sh OUTPUT_DIRECTORY/simplepolish-edittagger-v10-compiled
```

`export_coreml.py` turns the weights `train.py` saves, and the scoring
network `fit_ranker.py` writes for them, into the bundle the app
loads. It then compares the exported model with PyTorch on 200 tuning-set
sentences. It needs `coremltools` beside the training packages, and an
unpacked earlier bundle for the tokenizer, word list and verb table (any
earlier archive, for example
`https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-edittagger-v8.aar`,
unpacked with `aa extract -i ARCHIVE -d v8-bundle`). It
writes `simplepolish-edittagger-v10-compiled/` (what the evaluation and the
simulator load), `simplepolish-edittagger-v10/` and
`simplepolish-edittagger-v10.aar` (what the app downloads; override with
`--name`), and prints the archive's byte count and SHA-256 for
`Shared/CleanupPrompt.swift`. The weights are stored in 8 bits by default
(`--quant int8`; `--quant float16` keeps 16 bits and `--quant int6` uses 6).
The network must score the 49 numbers `Shared/SpellingDecision.swift` computes;
the export refuses another width.

`scripts/evaluate-bundle.sh` compiles the app's code and prints, for the
bundle: exact matches on the seven hand-written sets with speed and peak
memory, and the tuning set's groups for the whole pipeline with
milliseconds and model passes a sentence. The last two arguments are
optional. With APPLE_TUNING.json, the guesses file `combine.py features`
read, it also runs the spelling stage alone on those guesses. With
PYTHON_SPELLING_OUTPUTS.json it counts how many of those outputs differ in
their words from Python's. That file must hold the network's choices without
the model's other tags, which the app applies in a later pass; the outputs
`ranker_experiment.py score` writes have them applied. It never reads the
frozen set. It takes about 20 minutes.

To see every candidate's numbers and score for the first 300 cases, in the
form of the fifth argument of `ranker_experiment.py score`:

```sh
swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
/tmp/run-english BUNDLE scripts/frozen/spelling-tuning.json /tmp/spelling.json --spelling-only --apple APPLE_TUNING.json --candidates /tmp/candidates.json
```

Where the app and `combine.py` knowingly differ: the app uses its own
apostrophe rule where Python has `with_apostrophes`, and the guards listed
under "Words the spelling stage leaves alone" in `docs/spelling.md` that
Python does not have yet.

To use the bundle in the iOS Simulator, build and install the app, then copy
the compiled folder into the app group as `simplepolish-edittagger-v10`:

```sh
GROUP=$(xcrun simctl get_app_container DEVICE com.jonclegg.SimplePolish groups | cut -f2)
mkdir -p "$GROUP/cleanup-model"
rm -rf "$GROUP/cleanup-model/simplepolish-edittagger-v10"
cp -R OUTPUT_DIRECTORY/simplepolish-edittagger-v10-compiled "$GROUP/cleanup-model/simplepolish-edittagger-v10"
```

On a Mac the app reads
`~/Library/Application Support/SimplePolish/Models/cleanup/simplepolish-edittagger-v10`.
