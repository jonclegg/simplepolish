# How spelling corrections are chosen

SimplePolish uses the same downloaded v6 model for grammar and word choice.
The spelling data shipped with the app is separate from that download.
No message history is used to train the app.

For a spelling flagged by Apple, the keyboard compares nearby keys, swapped
letters, pronunciation and Apple's suggestions. The language model also
predicts words that could fill the gap in the sentence. A prediction outside
the spelling list must be a close sound match. The score includes a bonus
for letter changes that recur across different words in the training data.
An unlikely winner can still be rejected.

The spelling list is ranked before the sentence is read, so the right word
is often missing from it: for "wate" it holds "watt" and "wade" but not
"wait". The words the sentence predicts are also compared when one is a
single slip from the misspelling, or about two slips with the same consonant
sounds. A looser match rewrites unfamiliar real words such as "braai".
A suggestion that isn't in the dictionary, such as "leamington" for
"lamington", needs the sentence to expect it.

Apple accepts some typos as fragments of foreign phrases and names, such as
"bak" and "pas". Up to four of these are checked in each stretch of text
the model reads at once, about 100 words. One changes
only to a common word the sentence strongly expects that differs by one
dropped key or two swapped keys.

For a word that's spelled correctly, the keyboard compares it with possible
alternatives in context. It considers the earlier corrections in the line.
An ordinary word needs stronger evidence to change than a known confusion.
Numbers, negation, identifiers and capitalized words have extra restrictions.
The grammar pass checks each proposed edit separately. A typo elsewhere
in the sentence isn't a reason to rewrite the rest of it.

## Rebuild and check the spelling data

Each row in `scripts/spelling-errors.txt` is a correct word followed by
synthetic misspellings. `python3 scripts/fit-spelling.py` removes the common
prefix and suffix of each pair and counts recurring changes of up to three
letters on either side. It writes `Shared/SpellingEdits.swift`. Neither
the training pairs nor the test messages are app resources.

Run from the project root on an Apple Silicon Mac:

```sh
python3 scripts/fit-spelling.py
git diff --exit-code -- Shared/SpellingEdits.swift
swiftc -O -whole-module-optimization Shared/*.swift scripts/evaluate-english.swift -o /tmp/evaluate-english
for suite in scripts/{spelling-development,english-development,sentence-endings,context-spelling}.json scripts/benchmarks/*.json; do
    /tmp/evaluate-english "$COMPILED_MODEL_DIRECTORY" "$suite" || exit 1
done
```

Set `COMPILED_MODEL_DIRECTORY` to the v6 directory containing the compiled
Core ML model and its vocabulary. The evaluator reports exact matches
separately for corrections and unchanged text, and prints each mismatch.
These are development examples. For an independent comparison, freeze the
code and run every candidate on the same unseen messages.

Mac timings and memory are for the command-line process with a loaded model.
Before release, run `PolishFidelityTests` with the model installed on a
physical iPhone and measure the keyboard extension itself. Apple's suggestions
can differ between iOS and macOS. Use `peakBytes` in a keyboard log entry,
not the app's memory or the footprint at the end of an individual request.

## What the comparisons measured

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
