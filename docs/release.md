# Release log

## 2026-12-22 — Big Polish puts back links, code and numbers it changed ([#37](https://github.com/jonclegg/simplepolish/pull/37))

- **For users:** most links, email addresses, file names and code come back
  exactly as typed, even when they contain what looks like a typo, and longer
  numbers keep their value.
  In 20 test texts today's model kept 14 intact before and 19 now. How it works
  and what it can't catch: [docs/big-polish.md](big-polish.md).
- **Operator:** run `xcodegen generate` and rebuild the app and keyboard
  together. No model download.
- **Cost:** none.

## 2026-12-22 — A second half-size model for Big Polish that also rewords, not in the app yet ([#36](https://github.com/jonclegg/simplepolish/pull/36))

- **For users:** nothing changes yet.
- **What it is:** the same size as the first (2.4 GB against today's 5.0 GB),
  taught rewording by Gemma 4 26B. On 250 real awkward posts an independent
  judge found it level with today's model (69 wins, 64 losses). It fixes more
  typing mistakes and leaves correct text alone more often, but fixes fewer
  wrong articles, prepositions and word forms (88% to 92% of today's). It uses
  no non-commercial training data. Scores, limits and how to repeat it:
  [scripts/bigpolish/training](../scripts/bigpolish/training/README.md).
- **Operator:** nothing to do. The model file is in the private training bucket.
- **Cost:** about $7 (estimated) of AWS Spot GPU time.

## 2026-12-22 — A half-size model for Big Polish, trained but not in the app yet ([#35](https://github.com/jonclegg/simplepolish/pull/35))

- **For users:** nothing changes yet.
- **What it is:** Gemma 4 E2B fine-tuned to correct text, 2.4 GB against
  today's 5.0 GB. On the final test sets it reaches at least 97% of today's model on
  those tasks. A later test on real awkward posts found it clearly worse than
  today's model at rewording, so it should not replace it.
  Scores, limits and how to repeat it:
  [scripts/bigpolish/training](../scripts/bigpolish/training/README.md).
- **Operator:** nothing to do. The model file is in the private training bucket.
- **Cost:** about $2.50 (estimated) of AWS Spot GPU time.

## 2026-12-21 — Big Polish is 2.4 to 3 times as fast in the app ([#34](https://github.com/jonclegg/simplepolish/pull/34))

- **For users:** the same model and the same quality, with less waiting. On an
  iPhone Air with SimplePolish in front, a 21-word message takes 0.9 s (was
  2.8 s), a 58-word paragraph 1.6 s (was 4.3 s) and a 135-word note 5.7 s (was
  14.0 s). From the keyboard in another app, where iOS leaves only the CPU, the
  same texts take 6.5 s, 10.9 s and 31.8 s (were 10.5 s, 18.7 s and 44.2 s).
  A hot phone is slower. How it works, and the smaller models that were tried:
  [docs/big-polish.md](big-polish.md).
- **Operator:** run `xcodegen generate` and rebuild the app. No model download.
- **Cost:** under $1 (estimated) of AWS Spot GPU time to score three smaller
  models, none of which is used. Both boxes shut themselves off. No training.

## 2026-12-19 — Background Big Polish and editable history ([#33](https://github.com/jonclegg/simplepolish/pull/33))

- **For users** — Repeat Big Polish requests from the keyboard use the CPU
  in the background to avoid llama.cpp error -3. Foreground requests still
  use the GPU. History shows the result first. Tap Edit to revise, run Polish
  or an installed Big Polish, undo the rewrite, and save in place. Original
  text stays available. Copy shows a checkmark and “Copied.”
- **Operator** — Rebuild the app and keyboard together. No model download
  or history migration is needed.
- **Cost** — No service charges. A 58-word paragraph previously took about
  20 seconds on the iPhone Air CPU versus 4 seconds on the GPU. Longer
  processing can use more battery.

## 2026-12-19 — Big Polish: optional Gemma 4 E4B rewrite in the app for the keyboard ([#32](https://github.com/jonclegg/simplepolish/pull/32))

- **For users:** iPhone only. Settings gains **Big Polish**: download
  Gemma 4 E4B (5.0 GB, from Hugging Face, pinned to one commit and checked
  against its SHA-256), plus a box to try it. The keyboard then shows a **Big
  Polish** button that rewrites the whole text box, fixing spelling and grammar
  like Polish and also rewording awkward sentences.
  - **In place:** after you open SimplePolish it stays running behind other
    apps for 30 minutes, kept alive by a silent audio session like dictation
    keyboards. Big Polish then rewrites the text right where you are, with no
    app switch. Keeping the app running costs some battery.
  - **When SimplePolish isn't running:** Big Polish opens it, and the keyboard
    swaps the result in when you tap ◀, if the text box hasn't changed;
    otherwise the result is in History.
  - **Speed on an iPhone Air:** about 2.4 s for a 21-word message, 3.7 s for a
    58-word paragraph and 10.3 s for 135 words, the same in the background.
  - **Quality:** 64.5 GLEU on JFLEG, the awkward-sentence test, against 59.7 for
    v10. It kept names exactly in 102 of 103 test sentences (v10: 100), including
    Opus, Sonnet, Siobhan and Calendly. An answer that adds or drops a name is
    replaced by the regular Polish for that piece, and the app and keyboard say
    so. It is a little worse than Polish at leaving already-correct text alone
    (91.8% against 98.4%).
  - **Unchanged:** Polish, Record and the keyboard's memory use. Comparison with
    Gemma 4 12B, Qwen3.5 4B and v10: [docs/big-polish.md](big-polish.md).
- **Operator:** run `xcodegen generate` in the repo root. The app now links
  llama.cpp b13468 (`Packages/LlamaCpp`, repackaged with an empty Simulator
  placeholder by `scripts/bigpolish/package-llama.sh` and hosted at
  `https://d36t08oi3ecji2.cloudfront.net/frameworks/llama-b13468-ios-simplaceholder.xcframework.zip`)
  and carries the `com.apple.developer.kernel.increased-memory-limit`
  entitlement and the `audio` background mode. Big Polish is compiled out of Simulator builds. No model upload:
  the app downloads the GGUF from Hugging Face.
- **Cost and licences:** model comparison on AWS Spot GPUs (g6.2xlarge and
  g4dn) cost under $2; every box powered itself off and no launch templates
  remain. Gemma 4 is under the Gemma license; the JFLEG test set
  (CC BY-NC-SA 4.0) is downloaded for scoring and not committed.

## 2026-12-17 — SimplePolish v10: faster cleanup pipeline, 49-feature Ranker v2, dialect preservation, and 35k-step RoBERTa-large (`gector-large-2`) ([#30](https://github.com/jonclegg/simplepolish/pull/30))

- **For users:** upgrades the on-device cleanup model and Swift pipeline to
  **SimplePolish v10** (`gector-large-2`, RoBERTa-large 355M, INT8 per-channel
  Core ML, 358 MB archive), cutting Core ML forward passes roughly in half
  (~45–55% faster on idle Mac hardware: 91.5–102.7 ms/sentence vs 198.6–203.6 ms
  on v9) while improving clean-text preservation, spelling on Wikipedia and
  TOEFL-Spell, and 5 of 7 grammar categories. Adds dynamic Stage-1→Stage-2
  in-place pruning with clear-winner rejection fallback, Stage-1→Stage-3 tag
  reuse, Stage-2 error-probability gating on ultra-frequent function words, a
  49-feature neural spelling ranker (`HIDDEN=24`), US/UK dialect preservation,
  55 lexicon additions, and safer modal/auxiliary tense, irregular plural, and
  morphological guards. Existing iPhone installs download v10 automatically on
  next launch and remove v9 after verification; Mac users click Download once
  in Settings > Cleanup.
  - **Spelling frozen set (3,085 sentences, 8.2 passes/sentence):** fixes
    **391 of 410 (95.4%)** TOEFL-Spell (v9: 94.1%, +1.3 pts), **331 of 352
    (94.0%)** Wikipedia misspellings (v9: 92.6%, +1.4 pts), **877 of 1,168
    (75.1%)** phone typing (v9: 75.7%), **145 of 362 (40.1%)** severe phone
    misspellings (v9: 42.3%), and leaves **492 of 500 (98.4%)** clean text
    (v9: 98.2%, +0.2 pts) and **281 of 293 (95.9%)** clean phone text
    (v9: 94.9%, +1.0 pt) unchanged.
  - **Grammar frozen set (2,268 sentences, 8.1 passes/sentence):** improves 5
    of 7 error categories and clean-text preservation — **60.0%** articles
    (v9: 55.0%, +5.0 pts), **29.3%** verb tense (v9: 26.8%, +2.5 pts),
    **40.0%** prepositions (v9: 38.2%, +1.8 pts), **62.9%** verb form
    (v9: 61.7%, +1.2 pts), **71.7%** agreement (v9: 70.7%, +1.0 pt), **60.6%**
    noun number (v9: 64.5%), and **41.8%** word form (v9: 44.8%) — while
    leaving **93.3%** of clean learner sentences unchanged (v9: 91.7%, +1.6 pts).
  - **Informal frozen set (300 Reddit sentences from GoEmotions, 4.3 passes/sentence,
    76.5 ms/sentence):** leaves **283 of 300 (94.3%)** unchanged (v9: 284, 94.7%).
  - **Hand-written sets (exact matches):** 277/300 on `english-300` (v9: 273, +4),
    241/250 on `english-250` (v9: 240, +1), 155/160 on `english-160` (v9: 155),
    103/112 on `spelling-development` (v9: 106), 68/72 on `english-development`
    (v9: 69), 60/62 on `sentence-endings` (v9: 60), and 194/204 on
    `context-spelling` (v9: 195). Peak Mac footprint: **64.0 MiB** (+61.5 MiB).
- **Operator:** run `xcodegen generate` in the repo root and in `Mac/`.
  Once approved, upload `simplepolish-edittagger-v10.aar` (`375,320,519` bytes,
  SHA-256 `091f638cf2e0198ff0c5e05d3ed9fb91c5224708091e57b851d348b783d3dcdd`) to
  `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-edittagger-v10.aar`.
  `simplepolish-edittagger-v9.aar` remains untouched on CloudFront so existing
  v9 installs keep working until updated; v10 installs remove v9 automatically
  once verified.
- **Cost and licences:** 35,000-step training (`gector-large-2` on `g6.xlarge`
  spot in `us-east-1`, ~7.0 hours at ~$0.80/hr) cost about **$5.60** of AWS
  spot GPU time; the spot fleet, instance, and launch template were deleted
  immediately after completion and verified terminated. Non-commercial /
  research-only sources used: `gector-roberta-large-5k` starting weights, plus
  FCE and W&I+LOCNESS learner corpora (never committed to git). Additional
  public datasets used: C4_200M (CC BY 4.0), GoEmotions (Apache 2.0), and
  Universal Dependencies EWT/GUM.

## 2026-12-17 — SimplePolish v9: RoBERTa-large (355M) cleanup model with expanded grammar and real-word typo data ([#29](https://github.com/jonclegg/simplepolish/pull/29))

- **For users:** upgrades the on-device cleanup model from RoBERTa-base (125M)
  to **SimplePolish v9** (`gector-large-1`, RoBERTa-large 355M, INT8 per-channel
  Core ML, 358 MB archive) trained on 3.7M filtered C4_200M grammar pairs (8× v8),
  1.2M real-word autocorrect/phone-slip pairs, learner grammar, and 6,214 clean
  informal Reddit/web sentences, paired with a two-stage neural spelling ranker
  (Stage-1 pre-ranker + Stage-2 in-place ranker), apostrophe typo coverage
  (`I'il`, `I'be`, `cant't`), and stricter confidence gating for optional commas.
  Existing iPhone installs download v9 automatically on next launch and remove v8
  after verification; Mac users click Download once in Settings > Cleanup.
  - **Spelling frozen set (3,085 sentences, 198.6 ms/sentence):** fixes
    **153 of 362 (42.3%)** badly misspelled phone words (v8: 142, 39.2%; v7: 128,
    35.4%; Mac 4B: 81, 22.4%), **884 of 1,168 (75.7%)** phone typing (v8: 73.9%;
    v7: 74.7%; 4B: 69.9%), **386 of 410 (94.1%)** TOEFL-Spell (v8: 93.7%; 4B:
    94.1%), **326 of 352 (92.6%)** Wikipedia misspellings (v8: 93.8%), and leaves
    **491 of 500 (98.2%)** clean text and **278 of 293 (94.9%)** clean phone text
    unchanged (v8: 97.4% / 94.5%).
  - **Grammar frozen set (2,268 sentences, 203.6 ms/sentence):** beats v8 in all
    7 error categories — **26.8%** verb tense (v8: 15.9%, +10.9 pts), **64.5%**
    noun number (v8: 54.8%, +9.7 pts), **44.8%** word form (v8: 36.3%, +8.5 pts),
    **38.2%** prepositions (v8: 33.5%, +4.7 pts), **55.0%** articles (v8: 51.8%,
    +3.2 pts), **70.7%** agreement (v8: 68.7%, +2.0 pts), and **61.7%** verb form
    (v8: 60.5%, +1.2 pts) — while leaving **91.7%** of clean learner sentences
    unchanged (v8: 93.5%).
  - **Informal frozen set (300 Reddit sentences from GoEmotions, 104.1 ms/sentence):**
    leaves **284 of 300 (94.7%)** unchanged (v8: 285, 95.0%).
  - **Hand-written sets (exact matches):** 273/300 on `english-300` (v8: 273,
    v7: 262, 4B: 256), 240/250 on `english-250`, 155/160 on `english-160`
    (v8: 153, v7: 150, 4B: 151), 106/112 on `spelling-development`, 69/72 on
    `english-development`, 60/62 on `sentence-endings`, and 195/204 on
    `context-spelling`. Peak Mac footprint: **65.0 MiB** (+62.5 MiB).
- **Operator:** run `xcodegen generate` in the repo root and in `Mac/`.
  Once approved, upload `simplepolish-edittagger-v9.aar` (`375,246,978` bytes,
  SHA-256 `a02255bba60b9cc7c03e0695415c91c52f456554c9d0988f17ac3f430b8c647d`) to
  `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-edittagger-v9.aar`.
  `simplepolish-edittagger-v8.aar` remains untouched on CloudFront so existing v8
  installs keep working until updated; v9 installs remove v8 automatically once
  verified.
- **Cost and licences:** data prep and 30,000-step training (`gector-large-1` on
  `g6e.xlarge` spot in `us-east-1`) cost about **$4.22** total of AWS spot time;
  all spot fleets, instances, and launch templates were deleted after completion.
  Non-commercial / research-only sources used: `gector-roberta-large-5k` starting
  weights, plus FCE and W&I+LOCNESS learner corpora (never committed to git).
  Additional public datasets used: C4_200M (CC BY 4.0), GoEmotions (Apache 2.0),
  and Universal Dependencies EWT/GUM.

## 2026-12-16 — SimplePolish v8: basic grammar, severe spelling, and informal-text preservation ([#28](https://github.com/jonclegg/simplepolish/pull/28))

- **For users:** upgrades the on-device cleanup model to **SimplePolish v8**
  (`gector-10`, 163.8 MB compiled, 147 MB archive) and updates the Swift
  spelling/grammar pipeline so Polish and Record fix basic English grammar
  and badly misspelled words while leaving casual informal writing alone
  (`lol`, `tbh`, `gonna`, `kinda`, `dude`, `nah`, etc.). Existing iPhone
  installs download v8 automatically on next launch and remove v7 after
  verification; Mac users click Download once in Settings > Cleanup.
  - **Spelling frozen set (3,085 sentences, 77.5 ms/sentence vs 87 ms on v7):**
    fixes **142 of 362 (39.2%)** badly misspelled phone words (v7: 128,
    35.4%; Mac 4B: 81, 22.4%), **93.7%** of TOEFL-Spell (v7: 92.0%),
    **73.9%** of phone typing (v7: 74.7%; 4B: 69.9%), **93.8%** of
    Wikipedia misspellings (v7: 94.9%), and leaves **97.4%** of clean text
    and **94.5%** of clean phone text alone (v7: 98.6% / 93.9%).
  - **Grammar frozen set (2,268 sentences, 75.0 ms/sentence):** fixes
    **68.7%** agreement, **51.8%** articles, **54.8%** noun number,
    **33.5%** prepositions, **60.5%** verb form, **15.9%** verb tense,
    **36.3%** word form, and leaves **93.5%** of clean learner sentences
    unchanged (on the grammar tuning set, shipped v7 fixed 29.5% agreement,
    3.8% articles, 7.5% prepositions and 26.2% verb form).
  - **Informal frozen set (300 Reddit sentences from GoEmotions, 44.2 ms/sentence):**
    leaves **285 of 300 (95.0%)** unchanged.
  - **Hand-written sets (exact matches):** 273/300 on `english-300` (v7:
    262, 4B: 256), 243/250 on `english-250` (v7: 241), 153/160 on
    `english-160` (v7: 150, 4B: 151), 106/112 on `spelling-development`,
    70/72 on `english-development` (v7: 67), 60/62 on `sentence-endings`,
    and 196/204 on `context-spelling` (v7: 195). Peak Mac footprint: 57.4 MiB.
- **Operator:** run `xcodegen generate` in the repo root and in `Mac/`.
  The v8 archive (`simplepolish-edittagger-v8.aar`, `154,281,288` bytes,
  SHA-256 `7e14293703a8f3a2b5bdbc438772f36c758e7cd7b317efedb762030f2306608d`)
  is hosted at `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-edittagger-v8.aar`.
  `simplepolish-edittagger-v7.aar` remains untouched on CloudFront so
  existing v7 installs (which expect a 40-input spelling network) continue
  to work until updated; v8 installs remove v7 automatically once verified.
- **Cost and licences:** training cost about **$2.60** of AWS spot GPU time
  across four `us-east-1` runs (`gector-8a`, `gector-8`, `gector-9`,
  `gector-10`); all fleets and launch templates were deleted after each run.
  Non-commercial / research-only sources used: `gector-roberta-base-5k`
  starting weights, plus FCE and W&I+LOCNESS learner corpora (never
  committed to git). Additional public datasets used: C4_200M (CC BY 4.0)
  and GoEmotions (Apache 2.0).

## 2026-12-15 — SimplePolish v7 on iPhone and Mac ([#26](https://github.com/jonclegg/simplepolish/pull/26), [#27](https://github.com/jonclegg/simplepolish/pull/27))

- **For users:** the keyboard and the Mac app use a new cleanup model, v7,
  in place of v6 (iPhone) and 4B (Mac). A misspelled word is found by the
  model or by Apple's spell checker, and a small scoring network picks its
  replacement from the model's suggestions, Apple's guesses and nearby
  dictionary words (`docs/spelling.md`). On the frozen test set the app's
  pipeline fixes 74.7% of phone-typing sentences (v6: 50.5%, 4B: 69.9%),
  128 of 362 badly wrong words (27, 81), 94.9% of Wikipedia misspellings
  (92.9%, 97.4%) and 92.0% of learners' misspellings (90.2%, 94.1%), and
  leaves 98.6% of clean sentences alone (97.9%, 97.4%). On the hand-written
  sets it scores 262 of 300, 241 of 250 and 150 of 160; v6, whose rules
  were written against those sets, scores 274, 250 and 158. Known
  weaknesses: grammar the model doesn't flag ("I've never saw"), some
  unfamiliar names and dialect words rewritten ("Jae" to "Jane", "arvo" to
  "afternoon"), and "seperate" and "truely" slipping past Apple's flag
  because two regional dictionaries accept them. An iPhone downloads the
  147 MB model the next time the app is opened. A Mac shows Download in
  Settings > Cleanup and inserts raw dictation until v7 is downloaded; the
  2.49 GB 4B model is removed after v7 loads.
- **Operator:** run `xcodegen generate` in the repo root and in `Mac/`. The
  v7 archive (gector-6 weights, 154,313,150 bytes) is on the `polish/`
  CloudFront path as `simplepolish-edittagger-v7.aar`, and `CleanupPrompt`
  holds its size and SHA-256; re-exporting gives a different archive, so
  update both together (`scripts/training/README.md`). Training cost about
  $13 of AWS spot GPU time across nine runs (estimate from machine hours);
  about 19 GB of checkpoints and weights remain in
  `s3://simplepolish-training-us-east-1-423173602168`, roughly 40 cents a
  month. Speed and memory are measured on a Mac only (87 ms a sentence,
  53 MiB peak); not yet on an iPhone. The model starts from
  gector-roberta-base-5k, which is marked non-commercial.

## 2026-12-14 — Spelling fixes chosen by the sentence ([#22](https://github.com/jonclegg/simplepolish/pull/22))

- **For users:** When Polish or Record fixes a misspelled word, it can now
  pick a word the sentence calls for even when the spelling list didn't
  offer it: "Please wate for me" becomes "wait". Short typos that were left
  alone are fixed when the sentence makes the word clear ("sat by the lak",
  "Wich one do you want?", "Thier house"). An unfamiliar real word is no
  longer swapped for a rarer look-alike ("lamington" stayed "lamington").
  The gain is modest: on 240 new test sentences it got 205 right, up from
  192, and none of 68 replayed real messages changed. Wrong but correctly
  spelled words ("then" for "than") are not part of this change.
- **Operator:** Regenerate both Xcode projects and rebuild. No new model,
  download, service or cost. Checked on a Mac only; Apple's spelling flags
  differ on iOS, so run `PolishFidelityTests` on an iPhone before release.

## 2026-12-13 — English spelling and word choice ([#21](https://github.com/jonclegg/simplepolish/pull/21))

- **For users:** Polish and Record check for missing spaces, apostrophes,
  typing errors and words that sound right but change the meaning. They use
  the surrounding sentence to distinguish, for example, a manor from a
  manner. Repeated names keep the spelling you supplied earlier in the
  same passage. The checks run offline on iPhone and Mac.
- **Operator:** Regenerate both Xcode projects and rebuild. The app includes
  the new spelling data. Devices with the 148 MB v6 model need no new model
  download. The Mac upgrade from 4B still requires v6 as described below.
  No new service, paid training or hosting cost.

## 2026-12-12 — SimplePolish v6 on Mac ([#20](https://github.com/jonclegg/simplepolish/pull/20))

- **For users:** Dictation and ⌘⇧1 now use the iPhone keyboard's cleanup model
  and sentence-ending rules. Selected text appears as one completed edit.
  Download v6 (148 MB) once in Settings > Cleanup, even if you had 4B.
  Dictation inserts raw text until then. After v6 loads successfully, the app
  removes the old 2.49 GB model. Speech recognition is unchanged. On both
  platforms, dictation keeps the corrected day in phrases such as
  “on Tuesday, no wait, Wednesday.”
- **Operator:** Run `xcodegen generate` in `Mac/` and the repo root, then rebuild. No
  new hosted model, service or training cost. Each Mac downloads the existing
  v6 archive and compiles it locally.

## 2026-12-12 — Missing sentence endings ([#19](https://github.com/jonclegg/simplepolish/pull/19))

- **For users:** Polish and Record can add a missing period or question mark
  at the end of English prose. The check runs after long text is reassembled
  and skips bullet items, protected links and existing punctuation.
- **Operator:** Regenerate with `xcodegen generate` to include the new tests.
  Rebuild the app and keyboard together. No new model, download, service cost
  or migration.

## 2026-12-12 — Preserve names and meaning in English keyboard cleanup ([#17](https://github.com/jonclegg/simplepolish/pull/17))

- **For users:** Polish and Record on iPhone are less likely to replace unfamiliar
  names, change who did something, or change a present-tense statement to past tense.
  The keyboard checks multiword place names together, repairs common missing spaces
  and distinguishes hesitations from replies like “uh uh”. It protects links,
  email addresses, inline code and quoted terms. To preserve regional English,
  it may leave a typo alone when no correction fits the sentence well.
- **Operator:** Regenerate with `xcodegen generate` for the English test data and
  rebuild the iPhone app and keyboard together. No migration, new model
  download, training, or added service cost. Processing stays on the device.

## 2026-12-10 — SimplePolish v6 iPhone CoreML Edit-Tagger + Noisy-Channel MLM + Phonetic/QWERTY Spelling Engine ([#16](https://github.com/jonclegg/simplepolish/pull/16))

- **For users:**
  - **7× better on unseen real iPhone posts, 10× faster, and well inside iOS keyboard RAM:**
    iPhone cleanup switches from `SimplePolish 120M` (generative Gemma-3 on `llama.cpp`/Metal)
    to **SimplePolish v6**, a 4-stage blended architecture running entirely on **Apple's Neural
    Engine** via CoreML (zero Metal GPU, so cleanup runs faster and never hits iOS background GPU
    restrictions):
    1. **Layer 1 (`Shared/SpellingEngine.swift`):** combines `UITextChecker`, Double Metaphone
       phonetic matching, QWERTY-weighted Damerau-Levenshtein distance, a 62k modern English
       frequency lexicon (filtering out proper-noun noise while protecting modern terms like
       `normies`, `backend`, `debugging`, `lidar`), and missing-apostrophe contraction repair
       (`dont` → `don't`, `cant` → `can't`).
    2. **Stage 1–2 (Noisy-Channel Bidirectional MLM):** uses a tiny 0.64M-parameter residual MLM
       head KL-distilled from `roberta-base` onto the frozen `gector-roberta-base-5k` encoder,
       with exact chain-rule multi-subword log-probability scoring via `vImage` + `vDSP` over the
       memory-mapped (`mmap`) FP16 word embedding table to resolve severe spelling errors and
       real-word confusables (`lessor` → `lesser`, `savor` → `savior`, `their`/`there`, `then`/`than`).
    3. **Stage 3 (Iterative GECToR Edit-Tagging):** applies token-level grammar/tense/punctuation
       edits (`will be get fired` → `will get fired`, `were made merged` → `were merged`,
       `Elon build` → `Elon built`) using fixed-length 128-token ANE inference without ever
       inventing new typos or hallucinating rewrites.
    4. **Stage 4 (Post-polish):** standardizes unambiguous tech acronyms (`SVG`, `CLI`, `SQL`,
       `REST API`, `UI`, `AGI`, `BTC`) and mixed-case brands (`iOS`, `GitHub`, `OpenAI`,
       `Tesla's`), capitalizes sentence starts, and preserves exact paragraph/bullet breaks.
  - **Measured benchmarks (compiled Swift + CoreML INT8 on Apple Neural Engine):**
    - **Unseen Dec 9–10 real iPhone posts:** **7/8 (87.5%)** — up from **1/8 (12.5%)** on
      `SimplePolish 120M v4` (and ahead of Mac `SimplePolish 4B`'s 4/8 strict / 5/8 functional).
    - **60-case torture suite:** **45/60 (75.0%)** strict (**15/16** adversarial unseen,
      **5/5** autocorrect, **5/5** QWERTY real-word, **4/4** faithful voice, **3/3** prompt
      injection, **1/1** multi-paragraph bullets).
    - **Memory & speed:** **+37.8 MB** load RAM / **+51.5 MB** peak `phys_footprint` delta
      (**53.3 MB** total process peak — >120 MB below iOS's ~177 MB keyboard Jetsam limit),
      **~200–300 ms** load, **94.4 ms/case** average latency across all 68 cases.
  - **Smaller iOS app binary:** removes `llama.cpp` (`Packages/LlamaCpp` and `Shared/LlamaRunner.swift`)
    from iOS; Mac stays on **SimplePolish 4B** (`2.49 GB` GGUF via `Mac/Packages/LlamaCpp`).
- **Operator:**
  - **Training & export cost:** ~$0.07 total one-time AWS EC2 GPU spend (`g6.2xlarge` spot +
    `g6.xlarge` L4 in `us-east-1`, both terminated immediately after completion).
  - **Verified artifact (ready for CloudFront `polish/` upload once approved):**
    - `simplepolish-edittagger-v6.aar` (LZFSE Apple Archive containing INT8 `SimplePolishEditTagger.mlpackage`,
      mmap-able FP16 embeddings, tokenizer, edit tags, compact verb table, and clean English lexicon):
      `154,963,119` bytes (`148 MB`), `SHA-256: c05c3b0fa100349b0a4421a49cbee056c1a0eeebae1a648f21b7b48746d4332d`
      → `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-edittagger-v6.aar`
  - **Ongoing cost:** A few cents/month in S3 storage + CloudFront transfer. On iPhone, existing
    installs download `simplepolish-edittagger-v6.aar`, extract via native `AppleArchive`, compile
    `SimplePolishEditTagger.mlmodelc` once for the device's Neural Engine, and delete the `.mlpackage`,
    `.aar`, and superseded `simplepolish-gemma3-120m-v4-Q4_K_M.gguf`.

## 2026-12-09 — SimplePolish v4 Gemma-3 cleanup models: 88.5 MB on iPhone, 4B on Mac ([#15](https://github.com/jonclegg/simplepolish/pull/15))

- **For users:**
  - **Device-matched Gemma-3 cleanup models + Apple spell-checker hints:**
    SimplePolish switches from Qwen3.5-2B v3 (1.29 GB on both devices) to two
    purpose-built Gemma-3 v4 models sharing the same prompt, on-device Apple
    spell-checker `<hints>` (`UITextChecker` on iOS, `NSSpellChecker` on macOS),
    and output guards in `Shared/CleanupPrompt.swift`:
    - **iPhone:** **SimplePolish 120M** (`88.5 MB`, Q4_K_M, distilled and
      English-pruned from our 4B teacher) — **14.5× smaller** than v3, keeping
      the keyboard extension fast and well inside iOS's memory limit while
      jumping from **42/60 (70.0%)** to **51/60 (85.0%)** (**7/7** on Jon's new
      real iPhone failures). Uses `Q8_0` KV cache + FlashAttention (~9 MiB at
      `ctx=1024`) to preserve full accuracy on Gemma-3's single KV head, and
      budgets `<hints>` tokens against the 1,024-token context limit.
    - **Mac:** **SimplePolish 4B** (`2.49 GB`, fine-tuned Gemma-3-4B-it,
      Q4_K_M) — reaches **56/60 (93.3%)** strict on Apple Metal (**59/60**
      functional; 3 of the 4 strict misses are optional commas or `"Wait."` vs
      `"wait"`), including **16/16** unseen adversarial cases, **5/5**
      autocorrect, and **7/7** real iPhone v4 new failures, at ~0.4–1.1s for
      typical sentences.
- **Operator:**
  - **Training & export cost:** One-time AWS Spot GPU/CPU cost of ~$2.10 total
    across `g6.2xlarge` teacher LoRA fine-tuning, `120M` distillation +
    English vocabulary pruning, and `m7i.4xlarge` `4B` GGUF export (3.6 min,
    ~$0.03); all instances terminated.
  - **Verified artifacts (hosted on our CloudFront mirror):**
    - iPhone (`simplepolish-gemma3-120m-v4-Q4_K_M.gguf`): `88,534,240` bytes
      (`88.5 MB`), `SHA-256: 37b7583c861374e60808b91540cc88cafe5f381848f78689bbad97ca1101e5bc`
      → `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-gemma3-120m-v4-Q4_K_M.gguf`
    - Mac (`simplepolish-gemma3-4b-v4-Q4_K_M.gguf`): `2,489,893,760` bytes
      (`2.49 GB`), `SHA-256: 4fd3a996ac9c612ccb3fe3ee3dc752f1ca8a20f43e2d925089ba8d6015ef3c93`
      → `https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-gemma3-4b-v4-Q4_K_M.gguf`
  - **Ongoing cost:** A few cents/month in S3 storage + CloudFront transfer.
    Existing iPhone installs download `SimplePolish 120M` automatically on next
    launch and remove `simplepolish-qwen3.5-2b-v3-Q4_K_M.gguf` after SHA-256
    verification; Mac users click Download once in Settings > Cleanup.

## 2026-12-07 — SimplePolish 2B v3 cleanup model for thumb-typed posts and autocorrect errors ([#14](https://github.com/jonclegg/simplepolish/pull/14))

- **For users:**
  - **Far fewer wrong-word substitutions and missed thumb typos:** Polish and
    dictation cleanup on iPhone and Mac now run **SimplePolish 2B v3** (freshly
    fine-tuned Qwen3.5-2B, 4-bit Q4_K_M GGUF, 1.29 GB) trained on a clean-first
    25,811-pair dataset covering real multi-paragraph posts (up to 1,443
    characters), QWERTY adjacent-key real-word typos, iOS autocorrect
    substitutions, tense preservation, and literal XML/code tags.
  - On our 37-case held-out benchmark of Jon's real iPhone polish posts and
    unseen edge cases, strict accuracy jumped from **19/37 (51.4%)** on v2
    (**6/17** real iPhone posts) to **27/37 (73.0%)** on Apple Metal (**9/17**
    real iPhone strict) and **28/37 (75.7%)** on CUDA (**10/17** real iPhone
    strict) with zero hallucinations and zero tense-flipping regressions.
  - **Stays on 2B for iPhone keyboard stability:** A live probe of
    `Qwen3.5-4B-Q4_K_M` on iPhone Air hit `244–259 MB` peak RAM and was killed
    by iOS Jetsam ~5 seconds into keyboard polish. SimplePolish 2B v3 keeps the
    exact same `~64 MB` load delta as v2 and adds `avail=XXXMB` memory headroom
    logging in `EventLog.swift` on physical iOS devices.
- **Operator:** One-time training cost was ~$4.05 (~$2.26 OpenRouter dataset
  generation + ~$1.79 AWS EC2 `g6.2xlarge` spot in `us-east-1`, terminated
  after export and evaluation). The verified 1.29 GB model
  (`SHA-256: 95bd589d92e4428c0d8ddfc2ee00f02bc371af5452d77eea19e2b124f47579b4`,
  `1,285,209,568` bytes) is hosted on our CloudFront mirror
  (`https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-qwen3.5-2b-v3-Q4_K_M.gguf`,
  a few cents/month S3 storage + CloudFront transfer). Existing iPhone installs
  download it automatically on next launch and remove
  `simplepolish-qwen3.5-2b-v2-Q4_K_M.gguf` once SHA-256 verification passes;
  Mac users click Download once in Settings > Cleanup.

## 2026-12-06 — Fine-tuned SimplePolish 2B cleanup model and keyboard crash fix ([#13](https://github.com/jonclegg/simplepolish/pull/13))

- **For users:**
  - **Much stronger, faster polishing:** Polish and dictation cleanup on both
    iPhone and Mac now run **SimplePolish 2B** (our fine-tuned Qwen3.5-2B,
    4-bit Q4_K_M GGUF, 1.27 GB) instead of base Qwen3.5-2B. On our 65-case
    benchmark of real iPhone polish failures, brutal thumb typos, contextual
    homophones, spoken stutters/self-corrections, fragments, slang, and
    prompt-injection traps, it jumped from **32/50** (base Qwen3.5-2B) to
    **47/50** strict (**49/50** functional) on the 50 held-out cases and
    **15/15** on fresh unseen cases.
  - **Fits comfortably in the iPhone keyboard and runs faster:** Training the
    task directly into the weights shrinks prompt framing from ~480 tokens (6
    few-shot turns) to ~100 tokens (zero few-shot turns). Combined with Q4_0 KV
    cache and micro-batch size 16, peak iPhone keyboard footprint stays ~30–60
    MB below iOS's ~177 MB Jetsam limit while cutting prefill latency ~5×
    (~0.15–0.9s on Mac; ~1–2s typical on iPhone).
  - **Whole-note multi-paragraph context:** Multi-line and bulleted notes up to
    350 tokens are now polished in a single pass so later lines see earlier
    context while keeping exact blank lines and indentation intact.
  - **Keyboard crash fix:** Fixed the recurring iPhone keyboard extension crash
    in `viewWillAppear` where reading `textDocumentProxy.documentIdentifier`
    before UIKit attached the proxy triggered `EXC_BREAKPOINT` / `SIGSEGV`.
    Recording checks now wait for `viewDidAppear` / `textDidChange` using a
    nil-safe selector lookup, and remaining force-unwraps and unchecked
    continuations in the keyboard and shared download/history code were removed.
- **Operator:** One-time training cost was ~$5.50 (~$2.80 OpenRouter dataset
  generation + ~$2.70 AWS EC2 `g6.2xlarge` in `us-east-1`, terminated after
  quantizing). The verified 1.27 GB model is hosted on our CloudFront mirror
  (`https://d36t08oi3ecji2.cloudfront.net/polish/simplepolish-qwen3.5-2b-v2-Q4_K_M.gguf`,
  a few cents/month S3 storage + CloudFront transfer). Existing iPhone installs
  download it automatically on next launch and remove superseded cleanup models
  once SHA-256 verification passes; Mac users click Download once in Settings >
  Cleanup.

## 2026-12-05 — Dev builds install from wooten-labs.com ([#11](https://github.com/jonclegg/simplepolish/pull/11))

- **For users:** install dev builds from https://wooten-labs.com/simplepolish/dev/
  in Safari on the iPhone. The old yallware.com page is no longer updated.
- **Operator:** `buildtail --repo . --ota` now uploads to the wooten-labs.com
  bucket and CloudFront. Needs the buildtail change that makes its /builds/
  page link to the site it publishes to. Same few cents a month on S3.

## 2026-12-05 — Polish works in web text boxes with paragraphs ([#9](https://github.com/jonclegg/simplepolish/pull/9), [#10](https://github.com/jonclegg/simplepolish/pull/10))

- **For users:** Polish in a text box on a web page (Hacker News replies,
  for example) no longer stops with "The text changed while polishing" when
  the text has a blank line between paragraphs, and the polished text no
  longer comes out with its first words in the middle. Undo, and a second
  Polish after it, work there too. Polish into such a box now types the
  whole result at once instead of flowing in.
- **Operator:** none. No new running cost.

## 2026-12-05 — MIT license ([#7](https://github.com/jonclegg/simplepolish/pull/7))

- **For users:** SimplePolish's code is MIT licensed, so anyone may use,
  change and share it. The models and libraries it uses keep their own licenses.
- **Operator:** none. No new running cost.

## 2026-12-05 — iPhone home is your history, with Copy ([#8](https://github.com/jonclegg/simplepolish/pull/8))

- **For users:** the iPhone app opens to a list of everything you've said or
  polished, newest first, each with a Copy button; tap an entry for before and
  after. Record sits at the bottom. Setup (models, microphone, keyboard) shows
  at the top only while something isn't ready; otherwise it, the Try box and
  Clear History are under ⚙︎ Settings.
- **Operator:** none. No new running cost.

## 2026-12-05 — Public, with a new README ([#6](https://github.com/jonclegg/simplepolish/pull/6))

- **For users:** the repo is public. The README explains what SimplePolish does
  on iPhone and Mac, that it's free and runs entirely on-device, and how to
  build both apps from source.
- **Operator:** none. No new running cost.

## 2026-12-05 — The Mac app is SimplePolish too ([#4](https://github.com/jonclegg/simplepolish/pull/4))

- **For users:** the Mac app, until now Dogball Whisper, is called SimplePolish
  and wears the iPhone app's icon. Because it's a new app to macOS (new bundle
  ID `com.jonclegg.SimplePolishMac`), the first launch asks again for the
  microphone and Accessibility and starts with default settings. Models now
  live in `~/Library/Application Support/SimplePolish`: rename the old
  `~/Library/Application Support/DogballWhisper` folder to `SimplePolish` to
  keep any Whisper model you downloaded. Qwen3.5-2B downloads once either way.
- **Operator:** delete `/Applications/Dogball Whisper.app` after installing.
  Releases now publish to this repo, and notarizing needs a keychain profile
  named `SimplePolish` (`xcrun notarytool store-credentials SimplePolish`).
  No new running cost.

## 2026-12-05 — Switch cleanup model to Qwen3.5-2B ([#5](https://github.com/jonclegg/simplepolish/pull/5))

- **For users:** Polish and dictation cleanup on both the iPhone keyboard and
  the Mac app now run **Qwen3.5-2B** (4-bit GGUF, 1.28 GB) instead of S1-mini.
  - Fixes both common typos (`definately`, `accomodate`, `wierd`) and far
    phonetic misspellings (`phintropic` -> `philanthropic`, `burcracy` ->
    `bureaucracy`) while preserving proper nouns, tech terms, slang, and
    already-correct wording (70/71 on the 71-case benchmark vs 41/71 for
    S1-mini).
  - Real short text (`wait`, `please`, `lol`, `brb`, etc.) never returns empty
    anymore; only pure filler sounds (`um`, `uh um like`) return empty.
  - Uses ~35 MiB less peak dirty RAM in the iPhone keyboard extension on long
    pieces (~96 MiB vs ~132 MiB) thanks to Qwen3.5's hybrid architecture, though
    cleanup runs ~3× slower (~2.3 s short / ~9–10 s for a 150-word note on
    iPhone Air; Mac dictation cleanup timeout raised from 3 s to 12 s).
- **Operator:** On iPhone, existing installs automatically download
  `Qwen3.5-2B-Q4_K_M.gguf` (1.28 GB, pinned on HuggingFace, free, Apache 2.0)
  on next launch and remove the superseded `s1-mini-q4_k_m.gguf` once checksum
  verification passes. On Mac, existing installs open Settings > Cleanup and
  click Download once (until downloaded, dictation inserts the raw transcript);
  after verification, the old `s1-mini-q4_k_m.gguf` is deleted automatically.
  No new running cost.

## 2026-12-05 — The Mac app joins the repo

- **For users:** nothing changes in either app yet. The Mac app (Dogball
  Whisper) now lives in this repo under `Mac/`, with its history, beside the
  iPhone app, and both ask S1-mini in exactly the same words from one shared
  file, so they behave the same on the same text.
- **Operator:** `./scripts/install-both.sh` installs the Mac app and the iPhone
  app together. Push the `mac-v0.1.3` tag (or a later one) once this merges, so
  the Mac build can name its version. No new running cost.

## 2026-12-04 — Polish keeps your paragraph breaks

- **For users:** Polish in the keyboard leaves your paragraphs where you put
  them. Each paragraph is cleaned on its own, so Polish no longer joins two of
  your paragraphs or starts a new one mid-thought. It still adds a break where
  one belongs: in a paragraph of 5 or more sentences, or where a sentence opens
  a new topic ("Also", "Anyway"). Record still adds paragraph
  breaks to dictation, which arrives as one run of words.
  SimplePolish now has an app icon (the Whisper Polish icon) instead of a blank square.
- **Operator:** none. Install from Xcode, or OTA with
  `buildtail --repo . --ota` (new `.buildtail.yml`), which publishes to
  https://yallware.com/simplepolish/dev/. Hosting is a few cents a month on S3.

## 2026-11-22 — First version

- **For users:** a keyboard with Record (speech to clean text, through the
  app) and Polish (cleans up the whole text box), plus Undo. The app shows
  setup step by step, whether the keyboard is on, a box to try it in, and a
  History of every Record and Polish. All on the phone.
  Polish adds paragraph breaks at topic changes and keeps paragraphs to 3
  sentences or fewer. The keyboard is one big Record button with Undo and
  Polish beside it and a Keyboard button that switches back to your other
  keyboard; text flows in as it's typed, and each action confirms itself.
  Recording is a full screen with a timer and a waveform that follows your voice.
  Long recordings and long text are cleaned in pieces, so there's no length limit.
- **Operator:** none. Install from Xcode. First launch downloads about 1 GB of
  models (Parakeet from our CloudFront mirror, a few cents of transfer per
  install; S1-mini from HuggingFace, free).
