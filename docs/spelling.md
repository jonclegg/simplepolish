# How spelling corrections are chosen

SimplePolish uses one downloaded model, v10, for spelling, grammar and word
choice. No message history is used to train the app.

The model reads the sentence once and gives each word a tag. One tag,
`$SPELL`, means "this word is misspelled". Apple's spell checker
(`UITextChecker` on iPhone, `NSSpellChecker` on Mac) flags words too. A
word is looked at when the model tags it `$SPELL`, when the model gives it
at least a 3% chance of that tag, or when Apple flags it.

A looked-at word's candidates are:

- the 100 words the model finds likeliest at that place in the sentence,
- Apple's guesses (up to eight),
- nearby words from the word list: those that become the same letters as
  the typed word after taking up to two letters out of each (one, for words
  of four letters or fewer) and are at least 0.6 alike, plus words close on
  a QWERTY keyboard, longer words sharing a four-letter start, words with
  the same consonant sound, and common contractions close on a QWERTY
  keyboard.

For each candidate the keyboard collects what the model says about it:

- its log-probability at the typed word's place,
- how well it fills the gap when the typed word is blanked out, which also
  scores words longer than one vocabulary piece (one model pass for each
  length in pieces, up to six),
- for up to 8 candidates (budgeted across Apple's top guesses, the top
  blank-fillers, the closest words on a QWERTY keyboard, and then the
  remaining model and nearby words), what the model makes of the sentence
  with the candidate put in: whether it would keep the word, and whether
  the word and the rest of the sentence still look wrong (one model pass
  each).

These, with how alike the candidate and the typed word are (Python's
`difflib` ratio, how many letters they share at each end, raw and
length-normalized QWERTY keyboard distance, and whether they share a
consonant-sound key), how common each is in the word list, and Apple's
ranking, plus inflection-suffix, hyphenation, lexicon-without-Apple, US/UK
dialect, and proper-noun cues, make 49 numbers. A small network (49 numbers,
24 hidden units, one score; the average of several copies) scores every
candidate. The best one replaces the typed word when its score is above a bar.

The network and the bar are `spelling_ranker.json` in the model bundle.
`EditTaggerRunner.spellingDecisions` gathers all 49 numbers in the app,
`Shared/SpellingDecision.swift` scores them, and `scripts/training/fit_ranker.py`
fits the network directly from the app's candidate dumps (`features` in
`scripts/training/combine.py` and `scripts/training/ranker_experiment.py`
are the earlier 40-number Python reference).
`scripts/training/export_coreml.py` builds the bundle from trained weights
and a fitted network; `scripts/evaluate-bundle.sh` scores it.

## Words the spelling stage leaves alone

In the app and in the Python reference:

- A word Apple's American dictionary flags is not treated as flagged when
  one of Apple's other English dictionaries accepts it ("favourite",
  "braai", "arvo"): British, Australian, Canadian, Indian, New Zealand and
  South African. Singapore's is left out because it accepts "teh".
- Apple's flag alone is no reason to look at a capitalized word inside a
  sentence, unless one of Apple's guesses is a weekday or a month. Names
  are in no dictionary.
- "their", "there", "your", "its", "were" and "whose" are left to the next
  stage, which can write the contraction they may stand for ("Your going").

In the app only, so far:

- The first half of a contraction Apple accepts ("you" in "you're", "ai"
  in "ain't"). The contraction is spelled right; whether it is the wrong
  word ("you're mother") is for the next stage. Without this the stage
  wrote "your're".
- A word that may be a possessive typed without its apostrophe ("my
  sisters passport", "Emmas"), by the next stage's own test.
- A word the model finds likelier as itself with other capitals than as
  the chosen replacement ("sunday": "Sunday" is likelier than
  "Saturday"). Capitals are decided later.

Before the spelling stage, two rules put back what no single tag can: a
missing space ("pickme up", "onthe table") and a possessive's apostrophe
that Apple suggests ("the babys bottle"). Each needs the sentence to
prefer the repaired text.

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

Set `COMPILED_MODEL_DIRECTORY` to the `simplepolish-edittagger-v10-compiled`
folder `export_coreml.py` writes. The evaluator reports exact matches
separately for corrections and unchanged text, and prints each mismatch.
These are development examples written while v6's rules were tuned, so v10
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
