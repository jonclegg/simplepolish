# Frozen spelling test set

`spelling-frozen.json` holds 3,085 sentences for judging spelling correction.
It is built from published collections of mistakes many people make. It is
never tuned against: no rule or model may be adjusted to pass a sentence in
it. Training data must not use a word in `held-out-words.txt` or a sentence
in `held-out-sentences.txt`.

## What is in it

| Group | Sentences | What it tests |
| --- | --- | --- |
| `phone-typing` | 1,168 | Sentences as people submitted them on their own phones, with one or two wrong words. |
| `phone-severe` | 362 | One longer word badly wrong: a third to three fifths of its letters, often a different real word that autocorrect put there. |
| `phone-unchanged` | 293 | The same study's target sentences, already correct. |
| `wikipedia` | 352 | A common misspelling placed in a clean sentence. |
| `toefl-spell` | 410 | A misspelling from a learner's essay placed in a clean sentence. |
| `unchanged` | 500 | Clean sentences that must stay as they are. |

## Sources and licences

| Source | Used for | Licence |
| --- | --- | --- |
| [ITE Typing dataset](https://zenodo.org/records/12528163), Leino, Laine, Kurimo and Oulasvirta, Aalto University, 2024 | `phone-typing`, `phone-severe`, `phone-unchanged` | CC BY 4.0 |
| [Wikipedia: Lists of common misspellings, for machines](https://en.wikipedia.org/wiki/Wikipedia:Lists_of_common_misspellings/For_machines) | `wikipedia` misspellings | CC BY-SA 4.0 |
| [TOEFL-Spell](https://github.com/EducationalTestingService/TOEFL-Spell), Flor, Fried and Rozovskaya, 2019 | `toefl-spell` misspellings | CC BY-SA 4.0 |
| [Tatoeba](https://tatoeba.org/en/downloads) English sentences, CC0 file | Clean sentences | CC0 1.0 |

`spelling-frozen.json`, `held-out-words.txt` and `held-out-sentences.txt`
combine these sources and are licensed CC BY-SA 4.0, not under the
repository's MIT licence. The collections were downloaded on 2026-12-14.

Considered and not used: the Birkbeck files and the typing37k dataset state
no licence, JFLEG is non-commercial, and the GitHub Typo Corpus download no
longer exists.

## Rebuild

Download into one folder: `wikipedia/for_machines.txt` (the page's raw
text), `toefl/Annotations.tsv`, `tatoeba/eng_sentences_CC0.tsv.bz2`, and
from the ITE archive `processed2020/english/sentences.csv` and
`test_sections_labeled.csv` into `ite/`. Then:

```sh
python3 scripts/frozen/build.py DATA_DIRECTORY
```

Every choice is made from a hash of the text, so the same downloads give
the same file.

## Score

```sh
swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
/tmp/run-english "$COMPILED_MODEL_DIRECTORY" scripts/frozen/spelling-frozen.json /tmp/outputs.json
python3 scripts/frozen/score.py /tmp/outputs.json
```

Words are compared without case or punctuation, so an added comma or period
is not a change. A sentence counts as fixed only when every word matches.

## Results, 2026-12-14

Run on a Mac. Sentences where every word came out right:

| System | Phone typing (1,168) | Wikipedia (352) | TOEFL-Spell (410) | Clean left alone (793) |
| --- | --- | --- | --- | --- |
| v6 with PR #21 | 567, 48.5% | 328, 93.2% | 367, 89.5% | 776, 97.9% |
| v6 with PR #22 | 590, 50.5% | 327, 92.9% | 370, 90.2% | 776, 97.9% |
| mindtype-tagger-v1.6, 26M | 248, 21.2% | 218, 61.9% | 249, 60.7% | 787, 99.2% |
| mindtype-tagger-tiny-v1.6, 13M | 242, 20.7% | 200, 56.8% | 236, 57.6% | 782, 98.6% |

The `phone-severe` group was added afterwards, before anything was trained
or tuned, without changing the 2,723 sentences above. Of its 362 sentences,
v6 with PR #21 fixes 27 (7.5%), v6 with PR #22 fixes 27 and
mindtype-tagger-v1.6 fixes 22 (6.1%). Some can't be fixed by anyone: the
typist wrote "Saturday" where the sentence said "Sunday".

## Results for gector-10 (grammar, severe spelling and informal text), 2026-12-16

The app's whole pipeline on a Mac with the `gector-10` bundle (8-bit, 5-net
43-input spelling ranker fitted on `spelling-fitting.json` and
`informal-fitting.json`, bar `-0.3` chosen on tuning sets, this Mac's spell
checker), scored once on each frozen set after every code change, model
weight and bar was locked on the tuning sets.

| System | Phone typing (1,168) | Phone severe (362) | Wikipedia (352) | TOEFL-Spell (410) | Clean left alone (500) | Clean phone text left alone (293) |
| --- | --- | --- | --- | --- | --- | --- |
| `gector-10`, app pipeline | 863, 73.9% | 142, 39.2% | 330, 93.8% | 384, 93.7% | 487, 97.4% | 277, 94.5% |
| v7 (`gector-6`), app pipeline | 872, 74.7% | 128, 35.4% | 334, 94.9% | 377, 92.0% | 493, 98.6% | 275, 93.9% |
| SimplePolish 4B (2.49 GB) | 816, 69.9% | 81, 22.4% | 343, 97.4% | 386, 94.1% | 487, 97.4% | 275, 93.9% |

### Frozen grammar and informal sets

Two additional frozen sets were added for this climb:

- **Grammar (`build_grammar.py`, not committed):** built from FCE,
  W&I+LOCNESS and JFLEG (all non-commercial / research licences that forbid
  redistribution; never checked into git). `grammar-frozen.json` has 2,268
  one-mistake and clean learner sentences across 8 groups.
- **Informal English (`build_informal.py` → `informal-{fitting,tuning,frozen}.json`):**
  900 clean informal Reddit sentences (300 per split, hashed deterministically)
  from Google Research's [GoEmotions](https://github.com/google-research/google-research/tree/master/goemotions)
  dataset (Apache 2.0), containing everyday casual wording (`lol`, `dude`,
  `gonna`, `gotta`, `kinda`, `tbh`, `nah`, `wanna`, `bro`, `idk`, `imo`,
  `btw`, `pics`). `informal-{fitting,tuning,frozen}.json` are licensed
  Apache 2.0.

`gector-10` whole app pipeline on the two new frozen sets (scored once):

| Frozen group | Sentences | Fixed / left unchanged |
| --- | --- | --- |
| `informal-unchanged` (`informal-frozen.json`) | 300 | 285 (95.0%) |
| `agreement` (`grammar-frozen.json`) | 99 | 68 (68.7%) |
| `article` (`grammar-frozen.json`) | 400 | 207 (51.8%) |
| `noun-number` (`grammar-frozen.json`) | 155 | 85 (54.8%) |
| `preposition` (`grammar-frozen.json`) | 400 | 134 (33.5%) |
| `verb-form` (`grammar-frozen.json`) | 167 | 101 (60.5%) |
| `verb-tense` (`grammar-frozen.json`) | 246 | 39 (15.9%) |
| `word-form` (`grammar-frozen.json`) | 201 | 73 (36.3%) |
| `grammar-unchanged` (`grammar-frozen.json`) | 600 | 561 (93.5%) |

## Results for v7, 2026-12-15

The app's whole pipeline on a Mac with the shipped v7 bundle (gector-6
weights, 8-bit, this Mac's spell checker), scored once after every setting
was fixed on the tuning set. The Mac's earlier 4B model was run with
llama.cpp using the app's prompt and Apple's hints, without the app's
output clean-up.

| System | Phone typing (1,168) | Phone severe (362) | Wikipedia (352) | TOEFL-Spell (410) | Clean left alone (500) | Clean phone text left alone (293) |
| --- | --- | --- | --- | --- | --- | --- |
| v7, app pipeline | 872, 74.7% | 128, 35.4% | 334, 94.9% | 377, 92.0% | 493, 98.6% | 275, 93.9% |
| SimplePolish 4B (2.49 GB) | 816, 69.9% | 81, 22.4% | 343, 97.4% | 386, 94.1% | 487, 97.4% | 275, 93.9% |
| v6 with PR #22 | 590, 50.5% | 27, 7.5% | 327, 92.9% | 370, 90.2% | 776 of 793, 97.9% (both clean groups) | |

The frozen set was also scored once for each of five earlier candidate
models during the work, each after its settings were fixed; those results
are in PR #26. No setting was chosen from any of them.

## Earlier results for v7 with the seven-setting decision

These are for the gector-2 weights and the first decision stage, which the
scoring network in `docs/spelling.md` has replaced.

Run on a Mac with the gector-2 weights exported by
`scripts/training/export_coreml.py` (8-bit weights). "Python" is
`scripts/training/combine.py`: one pass, the model with Apple's guesses,
then the model's other tags. "Spelling stage" rows apply only the spelling
decisions, to compare the app's code with the Python reference.

| System | Phone typing (1,168) | Phone severe (362) | Wikipedia (352) | TOEFL-Spell (410) | Clean left alone (793) |
| --- | --- | --- | --- | --- | --- |
| Python, spelling stage only | 632, 54.1% | 55, 15.2% | 319, 90.6% | 359, 87.6% | 779, 98.2% |
| App, spelling stage only (`--spelling-only`) | 631, 54.0% | 56, 15.5% | 318, 90.3% | 358, 87.3% | 779, 98.2% |
| Python, all tags | 652, 55.8% | 59, 16.3% | 319, 90.6% | 359, 87.6% | 777, 98.0% |
| App, whole pipeline | 721, 61.7% | 57, 15.7% | 318, 90.3% | 358, 87.3% | 778, 98.1% |

The app's spelling stage and the Python reference give different words for
17 of the 3,085 sentences. The 8-bit weights move the model's word scores by
about 0.14, which changes the winner when two candidates are close.

The whole pipeline fixes 69 more phone-typing sentences than Python. It
fixes 78 that Python doesn't and misses 9 that Python fixes. Nearly all 78
come from rules the app already had and the Python reference lacks: missing
apostrophes ("cant", "im", "doesnt", which Python turns into "ca", "I",
"does"), and correctly spelled wrong words chosen by the sentence ("the
always do this" to "they", "would live to" to "love").

What the v6 numbers say:

- The keyboard handles classic misspellings well, about nine in ten.
- It fixes half of real phone typing mistakes. Of the 1,168, PR #22 leaves
  525 wrong and changes 42 to a different wrong word. Most of the misses are
  short words and real words: "Cam you", "nod read", "ro step out", "the
  could front".
- The [MindType taggers](https://huggingface.co/Mindscend/mindtype-tagger-v1.6)
  (Apache-2.0) change clean text less often but fix far fewer mistakes.
  They can only replace a word with one of 13,792 fixed words.

Limits of these results:

- Some phone typing targets can't be known from the sentence ("in" for
  "on", a misspelled surname), so 100% is not reachable. The reachable
  ceiling is unmeasured.
- The phone sentences are short emails and news lines typed as a copying
  task, not people's own messages.
- MindType ships no reference code. `run-mindtype.py` infers the word
  splitting, the start marker and the guard from the model card, with keep
  bias 2.0 and three passes as the card states. A different convention
  could change its numbers. Their card reports 91.6% on real misspellings
  with their own test set.
- Apple's spell checker differs between macOS and iOS, so v6 may score
  differently on an iPhone.
