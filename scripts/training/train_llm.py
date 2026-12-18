#!/usr/bin/env python3
"""Fine-tunes a generative language model on the SimplePolish v10 training mix.

Usage: python3 scripts/training/train_llm.py --work DIRECTORY --store PLACE [options]

DIRECTORY holds pairs.jsonl, and optionally grammar-pairs.jsonl, c4-pairs.jsonl,
realword-pairs.jsonl, and informal-pairs.jsonl. PLACE is an s3:// prefix or a
local directory where resumable checkpoints, tuning results, and the final
adapter are saved.

The model is trained with BF16 LoRA and completion-only loss masking so it
learns to fix spelling, grammar, and punctuation while leaving clean and
casual wording unchanged. It never reads any *-frozen.json file.
"""
import argparse
import functools
import json
import math
import pathlib
import random
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.request

import numpy
import torch
from peft import LoraConfig, PeftModel, get_peft_model
from transformers import AutoModelForCausalLM, AutoTokenizer

BASE_MODEL = "Qwen/Qwen3-4B-Instruct-2507"
SYSTEM_PROMPT = (
    "Fix spelling, grammar, and punctuation errors in the user's text. "
    "Keep the user's exact words, casual tone, slang, names, and phrasing "
    "whenever they are already fine. Return only the corrected text."
)
MAXIMUM_TOKENS = 384
GRAMMAR_KINDS = [
    b'"agreement"',
    b'"verb form"',
    b'"article"',
    b'"missing word"',
    b'"doubled word"',
]
LORA_TARGET_MODULES = [
    "q_proj",
    "k_proj",
    "v_proj",
    "o_proj",
    "gate_proj",
    "up_proj",
    "down_proj",
]
FROZEN_DIRECTORY = pathlib.Path(__file__).parent.parent / "frozen"


def log(message):
    print(f"[{time.strftime('%H:%M:%S')}] {message}", flush=True)


class Store:
    """Where checkpoints and results live: an s3:// prefix or local folder."""

    def __init__(self, place):
        self.place = place.rstrip("/")
        self.remote = place.startswith("s3://")

    def put_file(self, local_path, key):
        if self.remote:
            subprocess.run(
                ["aws", "s3", "cp", str(local_path), f"{self.place}/{key}", "--only-show-errors"],
                check=True,
            )
            return
        target = pathlib.Path(self.place) / key
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = pathlib.Path(f"{target}.partial")
        shutil.copyfile(local_path, temporary)
        temporary.replace(target)

    def put_directory(self, local_directory, key):
        if self.remote:
            subprocess.run(
                ["aws", "s3", "sync", str(local_directory), f"{self.place}/{key}", "--only-show-errors"],
                check=True,
            )
            return
        target = pathlib.Path(self.place) / key
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(local_directory, target)

    def get_file(self, key, local_path):
        if self.remote:
            listed = subprocess.run(
                ["aws", "s3", "ls", f"{self.place}/{key}"],
                capture_output=True,
                text=True,
            )
            if listed.returncode != 0:
                if listed.returncode == 1 and not listed.stderr.strip():
                    return False
                raise RuntimeError(f"could not check {self.place}/{key}: {listed.stderr.strip()}")
            subprocess.run(
                ["aws", "s3", "cp", f"{self.place}/{key}", str(local_path), "--only-show-errors"],
                check=True,
            )
            return True
        source = pathlib.Path(self.place) / key
        if not source.exists():
            return False
        shutil.copyfile(source, local_path)
        return True

    def get_directory(self, key, local_directory):
        if self.remote:
            listed = subprocess.run(
                ["aws", "s3", "ls", f"{self.place}/{key}/"],
                capture_output=True,
                text=True,
            )
            if listed.returncode != 0 and (listed.returncode != 1 or listed.stderr.strip()):
                raise RuntimeError(f"could not check {self.place}/{key}: {listed.stderr.strip()}")
            if not listed.stdout.strip():
                return False
            local_directory.mkdir(parents=True, exist_ok=True)
            subprocess.run(
                ["aws", "s3", "sync", f"{self.place}/{key}", str(local_directory), "--only-show-errors"],
                check=True,
            )
            return True
        source = pathlib.Path(self.place) / key
        if not source.exists():
            return False
        if local_directory.exists():
            shutil.rmtree(local_directory)
        shutil.copytree(source, local_directory)
        return True


class IndexedJsonLines:
    """Random-access reader over a JSONL file using byte offsets."""

    def __init__(self, path, match_bytes=None):
        self.path = path
        self.handle = None
        offsets = []
        matched = []
        offset = 0
        with path.open("rb") as stream:
            for line in stream:
                if match_bytes is not None and any(needle in line for needle in match_bytes):
                    matched.append(len(offsets))
                offsets.append(offset)
                offset += len(line)
        self.offsets = numpy.array(offsets, dtype=numpy.int64)
        self.matched = numpy.array(matched, dtype=numpy.int64)

    def __len__(self):
        return len(self.offsets)

    def read(self, index):
        if self.handle is None:
            self.handle = self.path.open("rb")
        self.handle.seek(int(self.offsets[index]))
        return json.loads(self.handle.readline())


def build_prompt_ids(tokenizer, noisy_text):
    messages = [
        {"role": "system", "content": SYSTEM_PROMPT},
        {"role": "user", "content": noisy_text},
    ]
    return tokenizer.apply_chat_template(
        messages,
        tokenize=True,
        add_generation_prompt=True,
    )


class PolishMixDataset(torch.utils.data.Dataset):
    """Samples the v10 multi-source mix with balanced clean identity across domains."""

    def __init__(self, work_directory, tokenizer, shares):
        self.tokenizer = tokenizer
        self.shares = shares
        self.end_of_turn_id = tokenizer.eos_token_id
        self.pairs = IndexedJsonLines(work_directory / "pairs.jsonl", match_bytes=GRAMMAR_KINDS)
        self.learners = self._optional_index(work_directory / "grammar-pairs.jsonl")
        self.web_corrections = self._optional_index(work_directory / "c4-pairs.jsonl")
        self.real_word_typos = self._optional_index(work_directory / "realword-pairs.jsonl")
        self.informal_clean = self._optional_index(work_directory / "informal-pairs.jsonl")

    @staticmethod
    def _optional_index(path):
        return IndexedJsonLines(path) if path.exists() else None

    def __len__(self):
        return len(self.pairs)

    def _sample_pair(self, index):
        generator = random.Random(index ^ 0x51A7BEEF)
        roll = generator.random()
        cursor = 0.0

        if self.learners and roll < (cursor := cursor + self.shares["learner"]):
            return self.learners.read(generator.randrange(len(self.learners)))

        if self.web_corrections and roll < (cursor := cursor + self.shares["c4"]):
            row = self.web_corrections.read(generator.randrange(len(self.web_corrections)))
            if generator.random() < self.shares["c4_clean_flip"]:
                return {"noisy": row["clean"], "clean": row["clean"]}
            return row

        if self.real_word_typos and roll < (cursor := cursor + self.shares["realword"]):
            row = self.real_word_typos.read(generator.randrange(len(self.real_word_typos)))
            if generator.random() < self.shares["realword_clean_flip"]:
                return {"noisy": row["clean"], "clean": row["clean"]}
            return row

        if self.informal_clean and roll < (cursor := cursor + self.shares["informal"]):
            return self.informal_clean.read(generator.randrange(len(self.informal_clean)))

        if len(self.pairs.matched) > 0 and roll < (cursor := cursor + self.shares["grammar_kind"]):
            matched_index = int(self.pairs.matched[generator.randrange(len(self.pairs.matched))])
            return self.pairs.read(matched_index)

        if roll < (cursor := cursor + self.shares["clean_identity"]):
            row = self.pairs.read(index)
            return {"noisy": row["clean"], "clean": row["clean"]}

        return self.pairs.read(index)

    def __getitem__(self, index):
        for attempt in range(8):
            row = self._sample_pair((index + attempt) % len(self.pairs))
            noisy_text = row["noisy"].strip()
            clean_text = row["clean"].strip()
            if not noisy_text or not clean_text:
                continue
            prompt_ids = build_prompt_ids(self.tokenizer, noisy_text)
            answer_ids = self.tokenizer.encode(clean_text, add_special_tokens=False) + [self.end_of_turn_id]
            if len(prompt_ids) + len(answer_ids) <= MAXIMUM_TOKENS:
                input_ids = prompt_ids + answer_ids
                labels = [-100] * len(prompt_ids) + answer_ids
                return {"input_ids": input_ids, "labels": labels}
        fallback = self.pairs.read(index % len(self.pairs))
        prompt_ids = build_prompt_ids(self.tokenizer, fallback["noisy"].strip()[:300])
        answer_ids = self.tokenizer.encode(fallback["clean"].strip()[:300], add_special_tokens=False) + [self.end_of_turn_id]
        input_ids = (prompt_ids + answer_ids)[:MAXIMUM_TOKENS]
        prompt_length = min(len(prompt_ids), max(0, len(input_ids) - 1))
        labels = [-100] * prompt_length + input_ids[prompt_length:]
        return {"input_ids": input_ids, "labels": labels}


def collate_training_batch(batch, pad_token_id):
    max_length = max(len(item["input_ids"]) for item in batch)
    input_ids = [
        item["input_ids"] + [pad_token_id] * (max_length - len(item["input_ids"]))
        for item in batch
    ]
    attention_mask = [
        [1] * len(item["input_ids"]) + [0] * (max_length - len(item["input_ids"]))
        for item in batch
    ]
    labels = [
        item["labels"] + [-100] * (max_length - len(item["labels"]))
        for item in batch
    ]
    return {
        "input_ids": torch.tensor(input_ids, dtype=torch.long),
        "attention_mask": torch.tensor(attention_mask, dtype=torch.long),
        "labels": torch.tensor(labels, dtype=torch.long),
    }


class DeterministicBatches(torch.utils.data.Sampler):
    """Deterministic batch order so spot restarts resume without drift."""

    def __init__(self, size, batch_size, first_step, total_steps):
        self.size = size
        self.batch_size = batch_size
        self.first_step = first_step
        self.total_steps = total_steps

    def __iter__(self):
        steps_per_epoch = self.size // self.batch_size
        order = None
        current_epoch = -1
        for step in range(self.first_step, self.total_steps):
            epoch = step // steps_per_epoch
            if epoch != current_epoch:
                current_epoch = epoch
                order = torch.randperm(
                    self.size,
                    generator=torch.Generator().manual_seed(epoch + 17),
                ).tolist()
            start = (step % steps_per_epoch) * self.batch_size
            yield order[start : start + self.batch_size]

    def __len__(self):
        return self.total_steps - self.first_step


@torch.no_grad()
def generate_corrections(model, tokenizer, texts, batch_size, device):
    """Batched greedy generation with left-padding, sorted by length for speed."""
    original_padding_side = tokenizer.padding_side
    tokenizer.padding_side = "left"
    indexed_prompts = [
        (position, build_prompt_ids(tokenizer, text))
        for position, text in enumerate(texts)
    ]
    indexed_prompts.sort(key=lambda pair: len(pair[1]))
    outputs = [""] * len(texts)
    pad_id = tokenizer.pad_token_id
    eos_id = tokenizer.eos_token_id

    try:
        for start in range(0, len(indexed_prompts), batch_size):
            chunk = indexed_prompts[start : start + batch_size]
            max_prompt = max(len(prompt) for _, prompt in chunk)
            max_new = min(220, max(48, int(max(16, max_prompt - 32) * 1.6)))
            padded = [[pad_id] * (max_prompt - len(prompt)) + prompt for _, prompt in chunk]
            mask = [[0] * (max_prompt - len(prompt)) + [1] * len(prompt) for _, prompt in chunk]
            input_tensor = torch.tensor(padded, dtype=torch.long, device=device)
            mask_tensor = torch.tensor(mask, dtype=torch.long, device=device)
            generated = model.generate(
                input_ids=input_tensor,
                attention_mask=mask_tensor,
                max_new_tokens=max_new,
                do_sample=False,
                temperature=None,
                top_p=None,
                top_k=None,
                pad_token_id=pad_id,
                eos_token_id=eos_id,
                use_cache=True,
            )
            completions = generated[:, max_prompt:]
            decoded = tokenizer.batch_decode(completions, skip_special_tokens=True)
            for (original_position, _), text in zip(chunk, decoded):
                outputs[original_position] = text.strip()
    finally:
        tokenizer.padding_side = original_padding_side

    return outputs


def evaluate_tuning_sets(
    model,
    tokenizer,
    device,
    eval_batch_size,
    work_directory,
    store,
    step,
    use_gradient_checkpointing,
):
    model.eval()
    if use_gradient_checkpointing:
        model.gradient_checkpointing_disable()
    try:
        for name in ("tuning", "grammar-tuning", "informal-tuning"):
            filename = "spelling-tuning.json" if name == "tuning" else f"{name}.json"
            cases_path = FROZEN_DIRECTORY / filename
            if not cases_path.exists():
                continue
            cases = json.loads(cases_path.read_text())
            started = time.time()
            predictions = generate_corrections(
                model,
                tokenizer,
                [case["input"] for case in cases],
                batch_size=eval_batch_size,
                device=device,
            )
            output_path = work_directory / f"{name}-step-{step}.json"
            output_path.write_text(json.dumps(predictions))
            score_text = subprocess.run(
                [sys.executable, str(FROZEN_DIRECTORY / "score.py"), str(output_path), "--cases", str(cases_path)],
                capture_output=True,
                text=True,
                check=True,
            ).stdout
            score_path = work_directory / f"{name}-step-{step}.txt"
            score_path.write_text(score_text)
            log(f"{name} at step {step} ({time.time() - started:.1f}s):\n{score_text}")
            store.put_file(output_path, f"results/{name}-step-{step}.json")
            store.put_file(score_path, f"results/{name}-step-{step}.txt")
    finally:
        if use_gradient_checkpointing:
            model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
        model.train()
        if device == "cuda":
            torch.cuda.empty_cache()


def watch_for_reclaim(stop_event):
    """Watches EC2 IMDSv2 for AWS's two-minute spot interruption warning."""
    def query_metadata(path, headers):
        request = urllib.request.Request(
            f"http://169.254.169.254/latest/{path}",
            headers=headers,
            method="PUT" if path == "api/token" else "GET",
        )
        return urllib.request.urlopen(request, timeout=2).read().decode()

    while not stop_event.is_set():
        try:
            token = query_metadata("api/token", {"X-aws-ec2-metadata-token-ttl-seconds": "60"})
            query_metadata("meta-data/spot/instance-action", {"X-aws-ec2-metadata-token": token})
            log("AWS spot reclaim notice received")
            stop_event.set()
        except OSError:
            time.sleep(5)


def save_checkpoint(model, optimizer, step, work_directory, store, named_key=None):
    checkpoint_directory = work_directory / "checkpoint-latest"
    if checkpoint_directory.exists():
        shutil.rmtree(checkpoint_directory)
    checkpoint_directory.mkdir(parents=True)
    model.save_pretrained(checkpoint_directory / "adapter")
    torch.save(optimizer.state_dict(), checkpoint_directory / "optimizer.pt")
    # Keep the published checkpoint intact until both new uploads finish.
    state_file = checkpoint_directory / "state.json"
    slot = 0
    if store.get_file("checkpoint/state.json", state_file):
        slot = 1 - json.loads(state_file.read_text())["slot"]
    state_file.write_text(json.dumps({"step": step, "slot": slot}))
    store.put_directory(checkpoint_directory / "adapter", f"checkpoint/{slot}/adapter")
    store.put_file(checkpoint_directory / "optimizer.pt", f"checkpoint/{slot}/optimizer.pt")
    store.put_file(checkpoint_directory / "state.json", "checkpoint/state.json")
    if named_key is not None:
        store.put_directory(checkpoint_directory / "adapter", f"checkpoints/{named_key}")
    log(f"saved checkpoint at step {step}")


def learning_rate_for_step(step, total_steps, base_rate, warmup_steps):
    if step < warmup_steps:
        return base_rate * (step + 1) / max(1, warmup_steps)
    progress = (step - warmup_steps) / max(1, total_steps - warmup_steps)
    cosine = 0.5 * (1.0 + math.cos(math.pi * min(1.0, progress)))
    return base_rate * (0.1 + 0.9 * cosine)


def merge_adapter_to_directory(base_model_name, adapter_directory, merge_directory, tokenizer):
    log(f"merging LoRA adapter from {adapter_directory} into {merge_directory}")
    base_model = AutoModelForCausalLM.from_pretrained(
        base_model_name,
        torch_dtype=torch.bfloat16,
        device_map="cpu",
    )
    peft_model = PeftModel.from_pretrained(base_model, str(adapter_directory))
    merged = peft_model.merge_and_unload()
    if merge_directory.exists():
        shutil.rmtree(merge_directory)
    merge_directory.mkdir(parents=True)
    merged.save_pretrained(merge_directory, safe_serialization=True)
    tokenizer.save_pretrained(merge_directory)
    log(f"merged BF16 model saved to {merge_directory}")


def load_or_initialize_model(arguments, work_directory, store, device, use_gradient_checkpointing):
    base_model = AutoModelForCausalLM.from_pretrained(
        arguments.model,
        torch_dtype=torch.bfloat16,
        attn_implementation="sdpa",
    )
    base_model.config.use_cache = False

    first_step = 0
    state_file = work_directory / "resume-state.json"
    if store.get_file("checkpoint/state.json", state_file):
        state = json.loads(state_file.read_text())
        first_step = int(state["step"])
        slot = state["slot"]
        adapter_resume_dir = work_directory / "resume-adapter"
        if not store.get_directory(f"checkpoint/{slot}/adapter", adapter_resume_dir):
            raise RuntimeError("checkpoint is missing its adapter")
        model = PeftModel.from_pretrained(base_model, str(adapter_resume_dir), is_trainable=True)
        log(f"resuming from step {first_step}")
    else:
        lora_config = LoraConfig(
            r=arguments.lora_rank,
            lora_alpha=arguments.lora_alpha,
            lora_dropout=0.05,
            bias="none",
            task_type="CAUSAL_LM",
            target_modules=LORA_TARGET_MODULES,
        )
        model = get_peft_model(base_model, lora_config)

    if use_gradient_checkpointing:
        model.enable_input_require_grads()
        model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})

    model.to(device)
    trainable = [parameter for parameter in model.parameters() if parameter.requires_grad]
    optimizer = torch.optim.AdamW(
        trainable,
        lr=arguments.rate,
        weight_decay=0.01,
        fused=(device == "cuda"),
    )
    if first_step > 0:
        if not store.get_file(f"checkpoint/{slot}/optimizer.pt", work_directory / "resume-optimizer.pt"):
            raise RuntimeError("checkpoint is missing optimizer state")
        optimizer.load_state_dict(torch.load(work_directory / "resume-optimizer.pt", map_location=device))
    return model, trainable, optimizer, first_step


def run_training_loop(
    arguments,
    model,
    trainable,
    optimizer,
    tokenizer,
    dataset,
    work_directory,
    store,
    device,
    eval_batch_size,
    use_gradient_checkpointing,
    first_step,
    stop_event,
):
    total_micro_steps = arguments.steps * arguments.grad_accum
    first_micro_step = first_step * arguments.grad_accum
    sampler = DeterministicBatches(len(dataset), arguments.batch, first_micro_step, total_micro_steps)
    loader = torch.utils.data.DataLoader(
        dataset,
        batch_sampler=sampler,
        num_workers=arguments.workers,
        collate_fn=functools.partial(collate_training_batch, pad_token_id=tokenizer.pad_token_id),
        pin_memory=(device == "cuda"),
    )

    step = first_step
    last_save_time = time.time()
    loss_sum = 0.0
    loss_steps = 0
    window_start = time.time()
    optimizer.zero_grad(set_to_none=True)
    model.train()

    for micro_index, batch in enumerate(loader, start=1):
        input_ids = batch["input_ids"].to(device, non_blocking=True)
        attention_mask = batch["attention_mask"].to(device, non_blocking=True)
        labels = batch["labels"].to(device, non_blocking=True)

        with torch.autocast(device_type=device, dtype=torch.bfloat16, enabled=(device == "cuda")):
            output = model(input_ids=input_ids, attention_mask=attention_mask, labels=labels)
            loss = output.loss / arguments.grad_accum

        loss.backward()
        loss_sum += float(output.loss.detach().cpu())

        if micro_index % arguments.grad_accum != 0:
            continue

        step += 1
        loss_steps += 1
        current_rate = learning_rate_for_step(step - 1, arguments.steps, arguments.rate, arguments.warmup_steps)
        for group in optimizer.param_groups:
            group["lr"] = current_rate

        torch.nn.utils.clip_grad_norm_(trainable, 1.0)
        optimizer.step()
        optimizer.zero_grad(set_to_none=True)

        if step % 100 == 0:
            elapsed = time.time() - window_start
            average_loss = loss_sum / max(1, loss_steps * arguments.grad_accum)
            examples_per_second = (loss_steps * arguments.batch * arguments.grad_accum) / max(0.01, elapsed)
            log(
                f"step {step}/{arguments.steps} | loss={average_loss:.4f} | "
                f"lr={current_rate:.2e} | {examples_per_second:.1f} ex/s"
            )
            loss_sum = 0.0
            loss_steps = 0
            window_start = time.time()

        if stop_event.is_set():
            save_checkpoint(model, optimizer, step, work_directory, store)
            sys.exit(75)

        if arguments.test_every > 0 and step % arguments.test_every == 0:
            save_checkpoint(model, optimizer, step, work_directory, store, named_key=f"step-{step}")
            last_save_time = time.time()
            evaluate_tuning_sets(
                model,
                tokenizer,
                device,
                eval_batch_size,
                work_directory,
                store,
                step=step,
                use_gradient_checkpointing=use_gradient_checkpointing,
            )
        elif time.time() - last_save_time >= arguments.save_minutes * 60.0:
            save_checkpoint(model, optimizer, step, work_directory, store)
            last_save_time = time.time()

    return step


def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", type=pathlib.Path, required=True)
    parser.add_argument("--store", required=True)
    parser.add_argument("--model", default=BASE_MODEL)
    parser.add_argument("--steps", type=int, default=10000)
    parser.add_argument("--batch", type=int, default=16)
    parser.add_argument("--grad-accum", type=int, default=4)
    parser.add_argument("--eval-batch", type=int, default=96)
    parser.add_argument("--rate", type=float, default=1.5e-4)
    parser.add_argument("--warmup-steps", type=int, default=300)
    parser.add_argument("--lora-rank", type=int, default=64)
    parser.add_argument("--lora-alpha", type=int, default=128)
    parser.add_argument("--test-every", type=int, default=2500)
    parser.add_argument("--skip-step0-eval", action="store_true")
    parser.add_argument("--save-minutes", type=float, default=10.0)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--learner-share", type=float, default=0.18)
    parser.add_argument("--c4-share", type=float, default=0.16)
    parser.add_argument("--realword-share", type=float, default=0.18)
    parser.add_argument("--informal-share", type=float, default=0.07)
    parser.add_argument("--grammar-kind-share", type=float, default=0.06)
    parser.add_argument("--clean-identity-share", type=float, default=0.05)
    parser.add_argument("--merge-out", type=pathlib.Path, default=None)
    return parser.parse_args()


def main():
    arguments = parse_arguments()
    assert arguments.grad_accum > 0, f"--grad-accum must be positive, got {arguments.grad_accum}"
    work_directory = arguments.work
    store = Store(arguments.store)

    if store.get_file("done.json", work_directory / "done.json"):
        log("run already finished")
        return

    tokenizer = AutoTokenizer.from_pretrained(arguments.model)
    if tokenizer.pad_token_id is None:
        tokenizer.pad_token = tokenizer.eos_token

    final_adapter = work_directory / "final-adapter"
    if store.get_directory("final/adapter", final_adapter):
        log("final adapter already exists in store; proceeding to merge")
        if arguments.merge_out is not None:
            merge_adapter_to_directory(arguments.model, final_adapter, arguments.merge_out, tokenizer)
        return

    device = "cuda" if torch.cuda.is_available() else "cpu"
    vram_gib = (
        torch.cuda.get_device_properties(0).total_memory / (1024 ** 3)
        if device == "cuda"
        else 0.0
    )
    use_gradient_checkpointing = device == "cuda"
    eval_batch_size = arguments.eval_batch if vram_gib >= 40.0 else min(arguments.eval_batch, 48)

    shares = {
        "learner": arguments.learner_share,
        "c4": arguments.c4_share,
        "c4_clean_flip": 0.25,
        "realword": arguments.realword_share,
        "realword_clean_flip": 0.20,
        "informal": arguments.informal_share,
        "grammar_kind": arguments.grammar_kind_share,
        "clean_identity": arguments.clean_identity_share,
    }
    dataset = PolishMixDataset(work_directory, tokenizer, shares)
    model, trainable, optimizer, first_step = load_or_initialize_model(
        arguments,
        work_directory,
        store,
        device,
        use_gradient_checkpointing,
    )

    trainable_count = sum(parameter.numel() for parameter in trainable)
    total_count = sum(parameter.numel() for parameter in model.parameters())
    log(
        f"model={arguments.model} | trainable={trainable_count:,}/{total_count:,} "
        f"({100 * trainable_count / total_count:.2f}%) | vram={vram_gib:.1f} GiB | "
        f"grad_ckpt={use_gradient_checkpointing} | batch={arguments.batch}x{arguments.grad_accum} | "
        f"pairs={len(dataset):,} learners={len(dataset.learners) if dataset.learners else 0:,} "
        f"c4={len(dataset.web_corrections) if dataset.web_corrections else 0:,} "
        f"realword={len(dataset.real_word_typos) if dataset.real_word_typos else 0:,} "
        f"informal={len(dataset.informal_clean) if dataset.informal_clean else 0:,}"
    )

    stop_event = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop_event.set())
    if store.remote:
        threading.Thread(target=watch_for_reclaim, args=(stop_event,), daemon=True).start()

    if first_step == 0 and arguments.test_every > 0 and not arguments.skip_step0_eval:
        evaluate_tuning_sets(
            model,
            tokenizer,
            device,
            eval_batch_size,
            work_directory,
            store,
            step=0,
            use_gradient_checkpointing=use_gradient_checkpointing,
        )

    final_step = run_training_loop(
        arguments,
        model,
        trainable,
        optimizer,
        tokenizer,
        dataset,
        work_directory,
        store,
        device,
        eval_batch_size,
        use_gradient_checkpointing,
        first_step,
        stop_event,
    )

    if final_adapter.exists():
        shutil.rmtree(final_adapter)
    final_adapter.mkdir(parents=True)
    model.save_pretrained(final_adapter)
    store.put_directory(final_adapter, "final/adapter")
    log(f"training finished at step {final_step}")

    if arguments.merge_out is not None:
        del optimizer, model, trainable
        if device == "cuda":
            torch.cuda.empty_cache()
        merge_adapter_to_directory(arguments.model, final_adapter, arguments.merge_out, tokenizer)


if __name__ == "__main__":
    main()
