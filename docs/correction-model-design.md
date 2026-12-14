# Design: a model trained to correct spelling and grammar

Status: proposal, 2026-12-14. Nothing here is built and nothing has been spent.

## Summary

Train the model the keyboard already runs (RoBERTa-base, 148 MB download) to
find and fix wrong words itself, instead of leaving that to Apple's spell
checker and about 3,000 lines of hand-written rules. Same size, same memory,
same speed on the phone. Estimated cost $30 to $80 of GPU time, capped at
$100, over about a week of work in four steps, each with a pass/fail check
before the next.

The model is for everybody, so it is trained and judged on mistakes many
people make, taken from published collections of real misspellings and
real phone typing. One person's messages are not the standard.

## What is wrong with the current design

The iPhone engine (v6) does spelling in three separate parts:

1. **Apple's spell checker decides which words are wrong.** A word it
   accepts is never looked at. It accepts "bak", "pas", "thru", "hors",
   "cal" and every correctly spelled wrong word ("then" for "than").
2. **Rules build a list of possible corrections** from keyboard distance and
   sound, without reading the sentence.
3. **A context judge picks from that list**, and more rules decide whether to
   accept its pick.

Measured problems, from [PR #22](https://github.com/jonclegg/simplepolish/pull/22):

- **The rules trade one error for another.** Letting "wate" become "wait"
  rewrote the real words "braai" and "prepone". Letting "Wich" become
  "Which" turned the name "Dav" into "Dad". Each fix needed a new exception.
- **The repo's tests overstate quality.** The six test sets pass 928 of 956
  because the rules were tuned against them. On 240 new sentences the
  engine passed 192 (80%). After PR #22, 205 (85%).
- **The context judge is weak, by construction.** In v6 the model's main
  body was frozen and only a small add-on (about 1 million of 125 million
  numbers) was trained to judge context, for about two minutes on 28,000
  sentences. In "There is a lak of evidence" it gives "lack" about a 1%
  chance. Because it is unreliable, the rules demand a very large margin
  before changing a real word, so "The plan landed at the airport" stays.
- **Nothing was trained on spelling mistakes.** The 54,075 training rows
  for v6 teach grammar edits, casing and fillers. Spelling is all rules.

History of what was tried:

| Version | Approach | Result |
| --- | --- | --- |
| v2 to v4 on iPhone | Small general chat model, fine-tuned (120M to 2B) | 2B was too slow and close to the memory limit. 120M scored 1 of 8 on unseen real posts. |
| v4 on Mac | Larger chat model (4B, 2.49 GB) | Good, 252 of 300 on the last benchmark. Far too big for the keyboard. |
| v6 | Grammar tagger plus Apple's checker plus rules | 216 of 300 on that benchmark as first shipped, 258 with the rules in PR #21, 80% on new sentences. |

## Proposal

Keep the v6 runtime. Retrain its weights so one model does what the three
parts do now.

**What the model does.** It reads the text once and, for every word, outputs
one of: keep, delete, a grammar edit (the existing 5,000 edit labels), or
"replace with this word" chosen from its 50,000-entry vocabulary. This is
the same kind of output v6 already produces, so it cannot invent sentences
the way a chat model can. It can only change words one at a time.

**What changes from v6.**

- The whole model is trained, not just an add-on, and it is trained on
  sentences that contain spelling mistakes. It learns to notice that
  "bak" is wrong in "put the milk bak" from the sentence, with no spell
  checker involved.
- The model's original fill-in-the-blank ability is kept as a second
  training goal, so its sense of context stays as good as the model it
  started from. v6 lost this and had to approximate it.
- One check stays as code: a replacement must be plausibly what was typed
  (close on the keyboard or in sound). That is one rule, not thousands,
  and it is what stops "braai" becoming "break".
- Apple's checker becomes optional input, not the gate.

**Words longer than one vocabulary entry.** About 30,000 common words are a
single entry and are predicted directly. Rarer, longer targets
("bureaucracies") are handled the way v6 does today: candidates from
spelling distance, scored by the model. This is the least certain part of
the design, and step 2 measures it.

**Training data.** Clean sentences with mistakes injected, so the right
answer is known:

- Source text in Jon's register: public forum comments on technology, plus
  general conversational English. Several million sentences.
- Real misspellings first. Published collections pair a misspelling with
  the word that was meant, as people actually wrote it: the Birkbeck
  spelling error corpus, Wikipedia's list of common misspellings, the
  GitHub Typo Corpus, and a large study of typing on phones (Palin et al.,
  2019, about 37,000 volunteers). Each known misspelling is placed into
  clean sentences that use the intended word. Availability and licence of
  each are to be confirmed in step 0; any that can't be used are dropped.
- Injected mistakes second, to cover words the collections don't:
  neighbouring keys, dropped and doubled letters, swapped letters, missing
  spaces and apostrophes, sound-alike words, and what phone autocorrect
  does to a typo (replace it with a nearby common word). How often each
  kind is injected is set from the phone typing study, not guessed.
- At least a third left unchanged, weighted toward names, slang, technical
  terms and regional words, so the model learns what to leave alone.
- No one person's messages are training data or the standard. The 26
  Polish inputs read from Jon's iPhone on 2026-12-14 are a small private
  check that the result holds on real use. They stay off the repo.

**How it is judged.** Three numbers on a frozen test set that is never
tuned against. It is built from misspellings held out of training (different
words, not just different sentences), a published grammar test set such as
JFLEG if its licence allows, and correct text full of names, slang and
technical terms:

- Mistakes fixed.
- Correct words wrongly changed. This matters more than the first.
- Peak memory and time per sentence in the keyboard on the iPhone.

The existing 956 sentences and the 204 in `scripts/context-spelling.json`
remain as regression checks only.

## Steps and checks

| Step | Work | Check before continuing | Est. cost |
| --- | --- | --- | --- |
| 0 | Confirm which published collections can be used. Build the frozen test set from them. Score v6 plus PR #22 on it. | At least 1,000 sentences, a third of them already correct. | $0 |
| 1 | Write the mistake injector and generate the data on the Mac. | A sample of 200 injected mistakes reads like real typing. | $0 |
| 2 | Train on a rented GPU. Evaluate on the Mac. Expect three to five runs. | Beats v6 on mistakes fixed and does not change more correct words. If not, stop and report. | $30 to $80 |
| 3 | Convert for the iPhone. Measure in the keyboard on Jon's phone. | Under 60 MB peak, no slower than v6. Needs Jon's OK to install. | $0 |
| 4 | Remove the rules the model replaces. Publish as v7. | Jon's OK to merge and publish. | A few cents a month, as now |

Step 2 runs on a spot GPU in AWS (`g6.2xlarge`, the same as earlier
training runs), with a self-shutdown timer, saving each checkpoint to S3 as
it finishes so a lost machine costs minutes. The estimate assumes 10 to 20
hours per run at roughly $0.40 to $0.50 an hour. That rate is from memory
of earlier runs and is not re-checked. Earlier training in this repo cost
$0.07 to $5.50 per version, but those runs were much shorter.

## Risks

- **The collections may not match phone typing today.** Birkbeck is mostly
  handwriting and older typing, and no public collection records what
  autocorrect substitutes. The phone typing study and the injector cover
  that gap, and the frozen test set reports each source separately so a
  weak area is visible.
- **Licences.** Some grammar collections allow research use only. Step 0
  settles this before any is used.
- **Names and new words.** A model that finds mistakes on its own will
  sometimes "fix" a name. The keyboard-plausibility check and the unchanged
  training examples limit this. The wrongly-changed number in step 2 is the
  gate.
- **Grammar may get worse.** Training the whole model can damage what v6
  already does well. Grammar edits stay in the training mix and the existing
  sets catch regressions.
- **Long rare words** may still need candidate lists, so some rule code
  stays.
- **Everyone downloads 148 MB again** when v7 ships.

## Alternatives considered

- **Keep adding rules.** Free. PR #22 shows the return: 13 more of 240
  sentences, 3 more of the 140 not tuned against.
- **A small model that rewrites the whole text letter by letter.** Handles
  any misspelling, but it writes output one piece at a time, which is
  several times slower on the phone, and it can change wording. The 120M
  chat model failed this way. Worth revisiting only if step 2 fails on long
  words.
- **A second model just for context.** Doubles the download and adds about
  23 MB of memory in a keyboard that has about 10 MB to spare.

## What is needed from Jon

Approval to spend up to $100 on step 2, after steps 0 and 1 are reviewed.
No examples are needed.
