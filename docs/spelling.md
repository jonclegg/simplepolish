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
for suite in scripts/{spelling-development,english-development,sentence-endings}.json; do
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
can differ between iOS and macOS.
