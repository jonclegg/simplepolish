# Training pairs for the correction model

Step 1 of `docs/correction-model-design.md`. These scripts write pairs of a
clean sentence and the same sentence with typing mistakes put in. Nothing
here trains a model and none of the output is committed: it is rebuilt from
public downloads in about two minutes on a Mac.

## Build

With the downloads from `scripts/frozen/README.md` in one folder, plus
Tatoeba's full English file (`eng_sentences.tsv.bz2`, CC BY 2.0 FR) in
`tatoeba-full/` and the ITE archive's `ITE_words/ac_words_en.csv` in `ite/`:

```sh
python3 scripts/training/typo_tables.py DATA_DIRECTORY TABLES_DIRECTORY
python3 scripts/training/generate.py DATA_DIRECTORY TABLES_DIRECTORY pairs.jsonl 2
python3 scripts/training/check.py pairs.jsonl
```

The same inputs give the same file. With the downloads of 2026-12-14 that is
3,908,032 pairs (525 MB) from 1,954,016 sentences, 31.6% of them left clean.

## Where the mistakes come from

`typo_tables.py` collects 112,103 distinct real mistakes with how often each
happened: what people typed on phones before autocorrect, what was still
wrong when they submitted the sentence, Wikipedia's common misspellings and
TOEFL-Spell. It also measures how many slips a wrong word has and of which
kinds. On phones before autocorrect, 77% of wrong words have one slip and
7% have three or more; 57% of the slips are a neighbouring key and a third
are a dropped letter. Words more than half wrong are left out of the table
because most are skipped or reworded, so the true share of badly wrong
words is higher.

`generate.py` puts one to three mistakes into a sentence, of four kinds:

| Kind | Mistakes | What it is |
| --- | --- | --- |
| real | 1,545,307 | A mistake someone really made on that word. |
| slips | 1,668,151 | One to five slips at the measured rates, for words the table lacks. |
| autocorrect | 413,017 | A different real word that starts the same way, as a phone substitutes for a badly typed one. |
| disaster | 293,005 | A longer word spelled by ear and typed carelessly, three to six slips at once. |

Names and rare words are never changed, because nobody can know how a
stranger's name is spelled and the model shouldn't guess.

## Nothing from the test set

Phone sentences in `scripts/frozen/held-out-sentences.txt` are skipped,
along with every mistake made while typing them. No mistake is kept or
invented for a word in `held-out-words.txt`. Sentences in the frozen set
are not used as clean text.

## How close the mistakes are to real ones

`check.py` compares generated mistakes with the real phone mistakes in the
frozen set, which the generator never saw:

| | Generated | Real phone |
| --- | --- | --- |
| One slip | 63.8% | 70.9% |
| Two slips | 19.8% | 6.9% |
| Three or more slips | 16.4% | 22.2% |
| Neighbouring key | 31.1% | 30.7% |
| Dropped letter | 30.0% | 33.5% |
| Extra letter | 18.9% | 20.2% |
| Doubled letter | 1.5% | 1.9% |
| Other letter | 18.5% | 13.7% |
| Typed word is a real word | 23.4% | 27.9% |

The kinds of slip match within a few points. Generated text has too many
two-slip words and too few badly wrong ones.

## Limits

- The clean text is Tatoeba: short sentences written for language learners,
  many about "Tom" and "Mary". It lacks the long, technical and casual
  writing people polish. A second source of clean text is needed before
  training; none is chosen yet.
- The pairs hold spelling mistakes only. Grammar edits, missing words,
  punctuation and capitalization still have to be added so the model keeps
  what v6 does today.
- The real phone mistakes come from people copying short emails and news
  lines in 2019 and 2020, not from their own messages.
- Tatoeba's full file is CC BY 2.0 FR and the typo table mixes CC BY and
  CC BY-SA sources. A model trained on them needs attribution; whether
  share-alike reaches a trained model is unsettled.
