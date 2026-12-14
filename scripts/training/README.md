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
6,670,256 pairs (1.62 GB), 30.9% of them left clean.

## Where the clean text comes from

| Source | Pairs | What it is |
| --- | --- | --- |
| Tatoeba | 3,762,592 | Short proofread sentences written for language learners. Each is used twice with different mistakes. |
| Stack Exchange | 2,907,664 | One to three neighbouring sentences from posts and comments that other people voted up, about cooking, travel, work, relationships and software. Long, technical and casual writing. |

`stack_exchange.py` leaves out code, quotations and links and keeps
3,760,302 sentences. Those posts have their own misspellings, so
`generate.py` skips any text containing a known wrong spelling (219,151
texts), so that a misspelling is never the answer the model is trained
toward.

## Where the misspellings come from

`typo_tables.py` collects 112,103 distinct real mistakes with how often each
happened: what people typed on phones before autocorrect, what was still
wrong when they submitted the sentence, Wikipedia's common misspellings and
TOEFL-Spell. It also measures how many slips a wrong word has and of which
kinds. On phones before autocorrect, 77% of wrong words have one slip and
7% have three or more; 57% of the slips are a neighbouring key and a third
are a dropped letter. Words more than half wrong are left out of the table
because most are skipped or reworded, so the true share of badly wrong
words is higher.

`generate.py` puts up to three misspellings into a text, and at most one
for every five words so a short text stays readable. There are four kinds:

| Kind | Mistakes | What it is |
| --- | --- | --- |
| real | 1,875,042 | A mistake someone really made on that word. |
| slips | 2,062,157 | One to five slips at the measured rates, for words the table lacks. |
| autocorrect | 489,447 | A different real word that starts the same way, as a phone substitutes for a badly typed one. |
| disaster | 376,913 | A longer word spelled by ear and typed carelessly, three to six slips at once. |

Names and rare words are never changed, because nobody can know how a
stranger's name is spelled and the model shouldn't guess. A recorded
"mistake" that is only a different form of the same word ("likes" for
"liked") is left out: that is a different sentence, not a typing mistake.

## Other mistakes

A word is changed only where the result is wrong whatever the writer meant.
"The dogs ran" is never turned into "The dog ran", because both are correct
and the model would learn to change correct text.

| Kind | Mistakes | Example |
| --- | --- | --- |
| confusable | 558,485 | "there" for "their", "should of" for "should have" |
| agreement | 380,866 | "he walk", "they was", "two dog", "a dogs" |
| verb form | 128,711 | "can works", "have went", "is go" |
| article | 58,451 | "a" for "an" |
| missing word | 404,732 | a dropped "the", "to", "is", "of" |
| missing space | 286,134 | "alot" |
| doubled word | 149,359 | "the the" |
| no final punctuation | 672,322 | |
| lowercase start | 463,042 | |
| all lowercase | 279,689 | |
| no apostrophes | 153,557 | "dont", "Im" |
| no comma | 101,484 | |
| lowercase i | 58,746 | |
| lowercase name | 44,969 | "london" |
| run-on | 44,312 | two sentences joined with no full stop |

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
| One slip | 62.7% | 70.9% |
| Two slips | 20.1% | 6.9% |
| Three or more slips | 17.3% | 22.2% |
| Neighbouring key | 30.6% | 30.7% |
| Dropped letter | 29.9% | 33.5% |
| Extra letter | 19.7% | 20.2% |
| Doubled letter | 1.4% | 1.9% |
| Other letter | 18.4% | 13.7% |
| Typed word is a real word | 24.6% | 31.6% |

The kinds of slip match within a few points. Generated text has too many
two-slip words and too few badly wrong ones.

## Limits

- The grammar mistakes follow a short list of rules. They cover what the
  rules name and nothing else, and nothing measures how close they are to
  mistakes people make. The frozen test set has no grammar group yet.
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
