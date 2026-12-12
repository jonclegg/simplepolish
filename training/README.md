# English keyboard experiments

This is a research harness. The phone app and extension do not load these weights.
The existing v6 Core ML model produces 5,001 edit scores for each token. Fit one
linear classifier per decision on those scores, not another language model:

- `name`: capitalize a lowercase name in context.
- `preserve`: veto an unlikely rewrite of a correct word.
- `restart`: recognize a spoken correction, subject to the additional constraints in `Challenge.swift`.

Each binary is 5,001 little-endian float32 weights and one float32 bias, including
the validation threshold. Total: 60,024 bytes. The pretrained backbone and its
tokenizer are pinned in `train.py`. Training uses its full precision weights
with bfloat16 inference; the Mac evaluation uses the actual quantized
keyboard package and the Mac spelling service. Expect differences on iOS.

## Training
Use Python 3.10+, PyTorch 2.7 and `transformers==4.57.3` on a disposable
CPU worker with bfloat16 support. Run `python -B -m unittest discover -s training` first. The generator
is deterministic; curated English templates are the only training input.
Training and validation contain no shared sentences. The validation examples
are synthetic, not an independent estimate of real-world accuracy.

```sh
OMP_NUM_THREADS=8 MKL_NUM_THREADS=8 python -u training/train.py checkpoints --checkpoint "$RUN_PREFIX/checkpoints"
```

Use a fresh private S3 prefix per experiment. A completed decision is copied
off the worker immediately, metrics first and weights last. To resume, sync the
same prefix back to the local `checkpoints` directory before running. Use the
same code and data for a resume. Set a shutdown timer before starting the
worker and terminate it when the command exits. Training does not publish a
model or read the keyboard history.

## Compare with the installed model
On Apple Silicon, provide the **compiled** v6 directory and the downloaded
checkpoint directory. Run the same inputs in separate processes to avoid
mistaking a warm model for a memory or latency improvement.

```sh
swiftc -O -whole-module-optimization Shared/*.swift training/*.swift training/tests/Boundaries.swift -o /tmp/boundaries
/tmp/boundaries
swiftc -O -whole-module-optimization Shared/*.swift training/*.swift training/tests/LongMessages.swift -o /tmp/long-messages
/tmp/long-messages "$COMPILED_MODEL" "$CHECKPOINTS"
swiftc -O -whole-module-optimization Shared/*.swift training/*.swift scripts/evaluate-english.swift -o /tmp/english
for cases in scripts/english-development.json training/intent-development.json; do
    /tmp/english "$COMPILED_MODEL" "$cases"
    /tmp/english "$COMPILED_MODEL" "$cases" "$CHECKPOINTS"
done
```

`Boundaries.swift` forces positive and negative predictions independent of
training. It checks that an apparent restart cannot leave half of a multiword
name or a grouped number behind. Eight further `boundary` messages in
`intent-development.json` test the whole pipeline. The baseline adds commas
to two of them, so a failed exact match need not imply a deletion.

The candidate scores each piece after the keyboard masks literals, restores
apostrophes and splits the message. It does not match corrections across pieces.
If more text follows, even on a new line, the replacement needs two following tokens in the same piece to
check for a partial name or amount. Unsupported token alignment or a single
word exceeding the 128-token window is an error. `LongMessages.swift` checks
the complete output for a multi-window note and a list of 20 distinct URLs
with a correction after the final paragraph break. It also checks expansion of
contractions before splitting and a surname spanning two lines.

The evaluator measures exact full-message matches, separates unchanged messages
from repairs, and prints warm latency and sampled process footprint. These
samples do not measure the peak footprint of a live iOS keyboard.

Do not replace the keyboard based on tuning scores. Evaluate fresh examples
against both versions, inspect any new changes to previously correct text, and
verify timing, memory, literal protection and Undo in the extension first.
