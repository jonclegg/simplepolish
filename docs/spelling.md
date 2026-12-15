# How spelling corrections are chosen

SimplePolish uses one downloaded model, v7, for spelling, grammar and word
choice. No message history is used to train the app.

The model reads the sentence once and gives each word a tag. One tag,
`$SPELL`, means "this word is misspelled". Apple's spell checker
(`UITextChecker` on iPhone, `NSSpellChecker` on Mac) flags words too. A word
that either of them flags is looked at:

- Its candidates are Apple's guesses (up to eight) and the 100 words the
  model finds likeliest at that place in the sentence.
- Each candidate's score is the model's log-probability for it there, plus
  `likeness` times how alike it and the typed word are (Python's `difflib`
  ratio, 0 to 1), plus a bonus when it is Apple's first guess or a later
  one. A candidate longer than one vocabulary piece, which the model can't
  score in one step, gets the fixed `long_word` score in place of a
  log-probability.
- The best candidate replaces the typed word when its score reaches a bar.
  The bar depends on who flagged the word: both, the model only, or Apple only.

Before that, a rule puts back a missing space ("pickme up", "onthe
table"): no single tag splits a word in two. It needs two dictionary words,
one of them a common short word or Apple's own suggestion, and the sentence
must prefer the pair.

The seven numbers are in `spelling_settings.json` in the model bundle.
`scripts/training/combine.py` is the Python reference and chooses them on
`scripts/frozen/spelling-tuning.json`; `Shared/SpellingDecision.swift` is the
same decision in the app. `scripts/training/export_coreml.py` builds the
bundle from trained weights.

For a word that's spelled correctly, the keyboard compares it with possible
alternatives in context. It considers the earlier corrections in the line.
An ordinary word needs stronger evidence to change than a known confusion.
Numbers, negation, identifiers and capitalized words have extra restrictions.
The grammar pass checks each proposed edit separately. A typo elsewhere
in the sentence isn't a reason to rewrite the rest of it.

## Check a model bundle

Run from the project root on an Apple Silicon Mac:

```sh
swiftc -O -whole-module-optimization Shared/*.swift scripts/evaluate-english.swift -o /tmp/evaluate-english
for suite in scripts/{spelling-development,english-development,sentence-endings,context-spelling}.json scripts/benchmarks/*.json; do
    /tmp/evaluate-english "$COMPILED_MODEL_DIRECTORY" "$suite"
done
```

Set `COMPILED_MODEL_DIRECTORY` to the `simplepolish-edittagger-v7-compiled`
folder `export_coreml.py` writes. The evaluator reports exact matches
separately for corrections and unchanged text, and prints each mismatch.
These are development examples written while v6's rules were tuned, so v7
does not match all of them. `scripts/frozen/README.md` has the test set
nothing is tuned against, and how to score it.

Mac timings and memory are for the command-line process with a loaded model.
Before release, run `PolishFidelityTests` with the model installed on a
physical iPhone and measure the keyboard extension itself. Apple's suggestions
can differ between iOS and macOS. Use `peakBytes` in a keyboard log entry,
not the app's memory or the footprint at the end of an individual request.

## What the v6 comparisons measured

These results are for v6 and its spelling rules, which v7 replaced.

`scripts/benchmarks/` holds three independently written synthetic batches.
The keyboard and the Mac 4B model were both run locally on Apple Silicon.
The Mac comparison used the 4B model with its original spelling hints, prompt
and output checks. Each example has one expected string. A comma or a
different regional spelling counts as a miss, just like a change of meaning.

- On 160 messages the first candidate tested on that batch matched 143,
  compared with 131 for build 23 and 152 for Mac 4B.
- On 250 messages a later candidate matched 231, compared with 204 for
  build 23 and 246 for Mac 4B.
- On 300 messages commit `8a3aaa3` matched 258, compared with 216 for
  build 23 and 252 for Mac 4B. It repaired 150 of 180 and left 108 of 120
  unchanged. Mac 4B repaired 148 and left 104 unchanged. The keyboard test
  process peaked at 53.6 MiB on Mac, not a physical iPhone measurement.

`scripts/context-spelling.json` holds 204 sentences where the right spelling
depends on the sentence, written for the change that added the paragraphs
above. They came from 240 written in four batches and are the ones the
keyboard gets right on a Mac, so they measure regressions only. Before the
change it matched 192 of the 240, after it 205. On the two batches run once
before any tuning it went from 68 to 69 of 80 and from 47 to 49 of 60. None
of the 68 replayed messages changed. Apple's flags differ on iOS, so this
set runs in the Mac tests only.

These are first-run results for different revisions, not a combined score.
Two inputs in the first batch and one in the second also appeared in earlier
examples. The last batch had no exact input overlap. The examples have now
been used for debugging. Repeating them measures regressions, not performance
on new writing. Don't infer general superiority from a six-message lead.
