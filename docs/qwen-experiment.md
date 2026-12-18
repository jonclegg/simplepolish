# Qwen3-4B cleanup experiments

Keep SimplePolish v10 for inline Polish. On the M5, even the faster Qwen configuration took about five to six times as long per sentence. On phone typing it substituted the wrong word 121 times in 1,168 cases. v10 did so 48 times.

## Inline Polish

We trained Qwen/Qwen3-4B-Instruct-2507 on the v10 mix of correction pairs, learner grammar, C4, real-word errors and informal Reddit text. BF16 LoRA used rank 64 and alpha 128 for 5,000 updates at effective batch 64 (320,000 examples). We merged the adapter and quantized to Q4_K_M. The original AWS run qwen3-4b-v3 cost about $11. The 2.32 GiB GGUF and training checkpoints stay outside Git.

Both sets of saved predictions were rescored with scripts/frozen/score.py against the same cases. Rates measure the target fix on errors and preservation on clean cases. The scorer ignores case and punctuation.

| Frozen group | Cases | v10 | Tuned Qwen |
|---|---:|---:|---:|
| Phone typing | 1168 | 75.1% | 70.3% |
| Severe phone errors | 362 | 40.1% | 36.7% |
| Wikipedia | 352 | 94.0% | 90.6% |
| TOEFL spelling | 410 | 95.4% | 93.9% |
| Clean | 500 | 98.4% | 97.8% |
| Clean phone | 293 | 95.9% | 93.5% |
| Clean informal | 300 | 94.3% | 97.0% |
| Agreement | 99 | 71.7% | 59.6% |
| Article | 400 | 60.0% | 51.0% |
| Noun number | 155 | 60.6% | 57.4% |
| Preposition | 400 | 40.0% | 46.2% |
| Verb form | 167 | 62.9% | 64.7% |
| Verb tense | 246 | 29.3% | 37.0% |
| Word form | 201 | 41.8% | 42.3% |
| Clean grammar | 600 | 93.3% | 88.0% |

The original M5 Metal run measured 642.6 ms median for 60 sentences and 537.1 ms with prompt lookup. Greedy outputs agreed on all 60. The v10 reference was about 92–103 ms per sentence. For individual paragraphs of roughly 45, 110 and 195 words, lookup reduced 3,154 to 2,624 ms, 6,400 to 2,007 ms and 11,883 to 3,098 ms respectively.

## Dictation

We used one prompt and greedy decoding without prompt lookup on both Q4_K_M files (llama-server build 12110, Apple Metal, one slot). The 24 synthetic cases were written before running either model. We compared word sequences against one reference per case, ignoring case and punctuation but retaining numbers and internal apostrophes. This can penalize acceptable rewrites. The test covers transcript editing only. It measures neither speech recognition nor iPhone latency.

| Reference matches | Original Qwen | Tuned Qwen |
|---|---:|---:|
| Hesitations and restarts | 3/6 | 1/6 |
| Explicit corrections | 1/6 | 0/6 |
| Mixed errors | 3/6 | 0/6 |
| Clean controls | 2/6 | 6/6 |

Original Qwen matched 7 of 18 messy references versus 1 for tuned Qwen. Some misses were reasonable, such as dropping “so” or adding “on” before Tuesday. But both models turned a correction from May fifth to May sixth into a choice between dates. Original Qwen followed a dictated instruction to write a poem and hit the token limit. That counts as a failure. Median request times across all 24 cases after warmup were 385 ms original and 368 ms tuned.

Keep automatic dictation replacement off. The original model removed more disfluencies, but tuning alone cannot explain the failures. This small synthetic sample and the two separate quantizations limit the comparison. [Inspect all inputs, references and outputs](dictation-results.json).

## Reproduction

Use Python 3 and llama-server on PATH. Supply the two local files below. The spelling and informal cases are in Git. Supply the separately generated learner grammar cases for full scoring.

```sh
python3 scripts/evaluate_dictation.py Qwen3-4B-Instruct-2507-Q4_K_M.gguf simplepolish-qwen3-4b-q4_k_m.gguf --out-dir /tmp/dictation
python3 scripts/evaluate_llm.py simplepolish-qwen3-4b-q4_k_m.gguf --out-dir /tmp/polish --latency-sample 60 \
  --cases spelling=scripts/frozen/spelling-frozen.json \
  --cases informal=scripts/frozen/informal-frozen.json \
  --cases grammar=/path/to/grammar-frozen.json
```

- [Original instruction model, Unsloth quantization](https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/blob/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf), SHA-256 `3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597`.
- Tuned model, SHA-256 `df095d678c92b6ebfb60dbf55cc4f2530f15fac89e40cbb50f0f64f6cca7d3b4`.

Training requires paid GPU capacity, the original S3 datasets and IAM instance profile. The archived launcher uses Spot only. For the experiment schedule pass `--steps 5000 --test-every 1250` after the region, fresh run name and time limit in hours. The script defaults to a longer schedule. The launcher creates a template that the operator should delete after use.

After a Spot interruption, reuse the same launch template with a replacement Spot instance before its original deadline, after confirming the prior instance has stopped. The launcher rejects existing prefixes. New runs alternate between two checkpoint slots and publish the active slot last. The original run predates that format. Use its exported GGUF for evaluation.
