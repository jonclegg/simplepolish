#!/usr/bin/env python3
"""Fine-tunes Gemma 4 E2B to correct text, with LoRA, on one 24 GB GPU.

Usage: python3 train.py TRAIN.jsonl PROMPT.txt OUTPUT_DIRECTORY STORE [--steps N] [--smoke]

Starts from Google's quantization-aware checkpoint, which loses little when
stored in 4 bits. The adapter and optimizer are copied to STORE (an s3://
folder) every SAVE_EVERY steps, and a rerun carries on from the last copy, so
a reclaimed Spot box costs minutes. Writes the merged model to
OUTPUT_DIRECTORY/merged.
"""
import argparse
import json
import math
import pathlib
import random
import subprocess
import time

import torch
from peft import LoraConfig, get_peft_model
from torch.utils.checkpoint import checkpoint as recompute
from transformers import AutoTokenizer, Gemma4ForCausalLM, Gemma4ForConditionalGeneration

BASE = "google/gemma-4-E2B-it-qat-q4_0-unquantized"
REVISION = "6befbaca7398925921802abd1f277b495b78b738"
TOKENS_PER_BATCH = 2048
LONGEST = 700
LEARNING_RATE = 2e-4
WARMUP_STEPS = 100
SAVE_EVERY = 500


def batches(examples, generator):
    """Batches of similar-length examples, each up to TOKENS_PER_BATCH with padding, in random order."""
    ordered = sorted(examples, key=lambda example: len(example[0]) + generator.random() * 8)
    result, current, longest = [], [], 0
    for example in ordered:
        longest = max(longest, len(example[0]))
        if current and longest * (len(current) + 1) > TOKENS_PER_BATCH:
            result.append(current)
            current, longest = [], len(example[0])
        current.append(example)
    result.append(current)
    generator.shuffle(result)
    return result


def tensors(batch, padding):
    longest = max(len(tokens) for tokens, _ in batch)
    inputs = torch.full((len(batch), longest), padding)
    labels = torch.full((len(batch), longest), -100)
    mask = torch.zeros((len(batch), longest), dtype=torch.long)
    for row, (tokens, answer_start) in enumerate(batch):
        inputs[row, :len(tokens)] = torch.tensor(tokens)
        labels[row, answer_start:len(tokens)] = torch.tensor(tokens[answer_start:])
        mask[row, :len(tokens)] = 1
    return inputs.cuda(), labels.cuda(), mask.cuda()


def load():
    """The whole checkpoint, and its text model alone as something to train.

    Gemma4ForCausalLM can't read this checkpoint itself: its names differ, and
    it would start from random weights with only a warning. The two share their
    weights, so training one changes the other."""
    whole, loading = Gemma4ForConditionalGeneration.from_pretrained(
        BASE, revision=REVISION, dtype=torch.bfloat16, output_loading_info=True)
    if loading["missing_keys"] or loading["mismatched_keys"]:
        raise SystemExit(f"weights not found in the checkpoint: {loading}")
    with torch.device("meta"):
        text = Gemma4ForCausalLM(whole.model.language_model.config)
    text.model, text.lm_head = whole.model.language_model, whole.lm_head
    text.cuda()
    # Half of the weights are a table that is only looked up; it stays in the computer's memory.
    table = text.model.embed_tokens_per_layer.cpu()
    table.register_forward_pre_hook(lambda module, inputs: (inputs[0].cpu(),))
    table.register_forward_hook(lambda module, inputs, output: output.cuda())
    return whole, text


def answer_loss(head, limit, hidden, targets):
    """Summed loss, a few hundred tokens at a time: each token has 262,144 scores."""
    def part(some_hidden, some_targets):
        scores = head(some_hidden).float()
        return torch.nn.functional.cross_entropy(torch.tanh(scores / limit) * limit, some_targets, reduction="sum")
    return sum(recompute(part, some_hidden, some_targets, use_reentrant=False)
               for some_hidden, some_targets in zip(hidden.split(256), targets.split(256)))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("train")
    parser.add_argument("prompt")
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("store")
    parser.add_argument("--steps", type=int, help="stop after this many steps; default is one pass over the data")
    parser.add_argument("--smoke", action="store_true", help="check the model's scores and speed, and save nothing")
    parser.add_argument("--start-from", help="an earlier run's state.pt: carry on from its weights with a new schedule")
    parser.add_argument("--learning-rate", type=float, default=LEARNING_RATE)
    arguments = parser.parse_args()
    checkpoint = arguments.output / "checkpoint"
    checkpoint.mkdir(parents=True, exist_ok=True)

    tokenizer = AutoTokenizer.from_pretrained(BASE, revision=REVISION)
    system = pathlib.Path(arguments.prompt).read_text(encoding="utf-8").strip()
    before = tokenizer.encode(f"<bos><|turn>system\n{system}<turn|>\n<|turn>user\n", add_special_tokens=False)
    after = tokenizer.encode("<turn|>\n<|turn>model\n", add_special_tokens=False)
    end = tokenizer.encode("<turn|>", add_special_tokens=False)
    assert len(end) == 1
    messages = [{"role": "system", "content": system}, {"role": "user", "content": "Hi there"}]
    template = tokenizer.apply_chat_template(messages, tokenize=False, add_generation_prompt=True, enable_thinking=False)
    assert tokenizer.encode(template, add_special_tokens=False) == before + tokenizer.encode("Hi there", add_special_tokens=False) + after, template

    with open(arguments.train, encoding="utf-8") as file:
        rows = [json.loads(line) for line in file]
    sources = tokenizer([row["input"] for row in rows], add_special_tokens=False).input_ids
    answers = tokenizer([row["output"] for row in rows], add_special_tokens=False).input_ids
    examples = []
    for source, answer in zip(sources, answers, strict=True):
        start = len(before) + len(source) + len(after)
        tokens = before + source + after + answer + end
        if len(tokens) <= LONGEST:
            examples.append((tokens, start))
    generator = random.Random(1)
    plan = batches(examples, generator)
    steps = min(arguments.steps or len(plan), len(plan))
    print(f"{len(examples)} of {len(rows)} texts, {len(plan)} batches, {steps} steps", flush=True)

    whole, model = load()
    print("attention:", model.config._attn_implementation, flush=True)
    inputs, _, mask = tensors(plan[0][:4], tokenizer.pad_token_id)
    if arguments.smoke:
        with torch.no_grad():
            cached = model(input_ids=inputs, attention_mask=mask, use_cache=True).logits
            uncached = model(input_ids=inputs, attention_mask=mask, use_cache=False).logits
        print("largest score difference without the cache:", (cached - uncached)[mask.bool()].abs().max().item(), flush=True)
    model = get_peft_model(model, LoraConfig(
        r=32, lora_alpha=32, lora_dropout=0.0, bias="none", task_type="CAUSAL_LM",
        target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"]))
    for parameter in model.parameters():
        if parameter.requires_grad:
            parameter.data = parameter.data.float()
    model.print_trainable_parameters()
    trainable = [parameter for parameter in model.parameters() if parameter.requires_grad]
    optimizer = torch.optim.AdamW(trainable, lr=arguments.learning_rate, weight_decay=0.01, fused=True)
    schedule = torch.optim.lr_scheduler.LambdaLR(optimizer, lambda step: min(1, (step + 1) / WARMUP_STEPS)
                                                 * 0.5 * (1 + math.cos(math.pi * min(1, step / steps))))
    if arguments.start_from:
        for parameter, saved in zip(trainable, torch.load(arguments.start_from, weights_only=True)["weights"], strict=True):
            parameter.data.copy_(saved)
    first = 0
    if not arguments.smoke:
        subprocess.run(["aws", "s3", "sync", f"{arguments.store}/checkpoint", str(checkpoint), "--only-show-errors"], check=True)
    if (checkpoint / "state.pt").exists():
        state = torch.load(checkpoint / "state.pt", weights_only=True)
        for parameter, saved in zip(trainable, state["weights"], strict=True):
            parameter.data.copy_(saved)
        optimizer.load_state_dict(state["optimizer"])
        schedule.load_state_dict(state["schedule"])
        first = state["step"]
        print(f"carrying on from step {first}", flush=True)

    model.train()
    started, total, seen = time.time(), 0.0, 0
    for step in range(first, steps):
        inputs, labels, mask = tensors(plan[step], tokenizer.pad_token_id)
        with torch.autocast("cuda", dtype=torch.bfloat16):
            hidden = model.base_model.model.model(input_ids=inputs, attention_mask=mask).last_hidden_state
            # Scores only where an answer token comes next.
            wanted = labels[:, 1:] != -100
            text = model.base_model.model
            loss = answer_loss(text.lm_head, text.config.final_logit_softcapping, hidden[:, :-1][wanted], labels[:, 1:][wanted]) / wanted.sum()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(trainable, 1.0)
        optimizer.step()
        schedule.step()
        optimizer.zero_grad(set_to_none=True)
        total += loss.item()
        if step == first:
            print(f"first loss {total:.3f}", flush=True)
        seen += 1
        if (step + 1) % 50 == 0:
            speed = (time.time() - started) / seen
            print(f"step {step + 1}/{steps} loss {total / 50:.4f} {speed:.2f}s a step, "
                  f"{(steps - step) * speed / 60:.0f} min left, {torch.cuda.max_memory_allocated() / 2**30:.1f} GB", flush=True)
            total = 0.0
        if not arguments.smoke and ((step + 1) % SAVE_EVERY == 0 or step + 1 == steps):
            torch.save({"weights": [parameter.data for parameter in trainable], "optimizer": optimizer.state_dict(),
                        "schedule": schedule.state_dict(), "step": step + 1}, checkpoint / "state.pt")
            subprocess.run(["aws", "s3", "sync", str(checkpoint), f"{arguments.store}/checkpoint", "--only-show-errors"], check=True)
    if arguments.smoke:
        return
    model.merge_and_unload()
    whole.save_pretrained(arguments.output / "merged")
    tokenizer.save_pretrained(arguments.output / "merged")
    print("merged", flush=True)


if __name__ == "__main__":
    main()
