"""Fit three small binary classifiers using the existing tagger's edit scores."""

import argparse
import json
from pathlib import Path
import subprocess

from huggingface_hub import hf_hub_download
from safetensors.torch import load_file
import torch
from torch import nn
from transformers import AutoTokenizer, RobertaConfig, RobertaModel

from examples import examples


MODEL = "gotutiyan/gector-roberta-base-5k"
REVISION = "adaac6fb919431fb5a038b1e449055ae638613a4"
DECISIONS = ("name", "preserve", "restart")
WIDTH = 5001


def load_tagger():
    state = load_file(hf_hub_download(MODEL, "model.safetensors", revision=REVISION))
    configuration = RobertaConfig(vocab_size=50266, max_position_embeddings=514, type_vocab_size=1,
                                  layer_norm_eps=1e-5, pad_token_id=1)
    encoder = RobertaModel(configuration, add_pooling_layer=False)
    encoder.load_state_dict({key.removeprefix("bert."): value for key, value in state.items()
                             if key.startswith("bert.") and key != "bert.embeddings.position_ids"})
    projection = nn.Linear(768, WIDTH)
    projection.load_state_dict({key.removeprefix("label_proj_layer."): value for key, value in state.items()
                                if key.startswith("label_proj_layer.")})
    tokenizer = AutoTokenizer.from_pretrained(MODEL, revision=REVISION)
    if tokenizer.convert_tokens_to_ids("$START") != 50265:
        raise ValueError("Incompatible tagger vocabulary")
    return encoder.eval(), projection.eval(), tokenizer


@torch.no_grad()
def features(rows, encoder, projection, tokenizer):
    # Match RoBERTaTokenizer.encodeGECToRWords, including the space on punctuation.
    vocabulary = sorted({word for row in rows for word in row.words})
    pieces = tokenizer([" " + word for word in vocabulary], add_special_tokens=False)["input_ids"]
    lookup = dict(zip(vocabulary, pieces, strict=True))
    output = []
    for start in range(0, len(rows), 256):
        batch = rows[start:start + 256]
        sequences, positions = [], []
        for row in batch:
            tokens = [0, 50265]
            for index, word in enumerate(row.words):
                if index == row.position:
                    positions.append(len(tokens))
                tokens.extend(lookup[word])
            sequences.append(tokens + [2])
        length = max(map(len, sequences))
        if length > 128:
            raise ValueError("Training example exceeds the keyboard context")
        padded = [tokens + [1] * (length - len(tokens)) for tokens in sequences]
        inputs = torch.tensor(padded)
        with torch.autocast("cpu", dtype=torch.bfloat16):
            hidden = encoder(inputs, attention_mask=inputs.ne(1)).last_hidden_state
            selected = hidden[torch.arange(len(batch)), positions]
            output.append(projection(selected).float())
    return torch.cat(output)


def fit(training, validation):
    inputs, targets, penalties = training
    check, expected, costs = validation
    center = inputs.mean(0)
    scale = inputs.std(0).clamp_min(0.1)
    normalized = (inputs - center) / scale
    layer = nn.Linear(WIDTH, 1)
    optimizer = torch.optim.AdamW(layer.parameters(), lr=0.00035, weight_decay=0.1)
    # Changing a good sentence costs more than leaving a possible typo alone.
    # For preservation the positive label is the conservative action.
    loss = nn.BCEWithLogitsLoss(reduction="none")
    best_cost = float("inf")
    for epoch in range(18):
        layer.train()
        for indices in torch.randperm(len(inputs)).split(256):
            batch = nn.functional.dropout(normalized[indices], p=0.15)
            logits = layer(batch).flatten()
            optimizer.zero_grad()
            (loss(logits, targets[indices]) * penalties[indices]).mean().backward()
            optimizer.step()
        with torch.no_grad():
            weights = layer.weight[0] / scale
            bias = layer.bias[0] - center @ weights
            scores = check @ weights + bias
            for threshold in (0., 1., 2., 3., 4.):
                incorrect = (scores >= threshold) != expected.bool()
                cost = costs[incorrect].sum().item()
                if cost >= best_cost:
                    continue
                best_cost = cost
                report = dict(epoch=epoch, threshold=threshold, cost=cost, count=len(expected),
                              false_positive=int((incorrect & ~expected.bool()).sum()),
                              false_negative=int((incorrect & expected.bool()).sum()))
                best = torch.cat([weights, (bias - threshold).reshape(1)]).clone()
    if not best_cost < float("inf") or not torch.isfinite(best).all():
        raise ValueError("No valid model")
    return best.cpu().numpy().astype("<f4").tobytes(), report


def subset(rows, tagger, decision):
    selected = [row for row in rows if row.decision == decision]
    targets = torch.tensor([float(row.positive) for row in selected])
    preserve = targets.bool() if decision == "preserve" else ~targets.bool()
    return features(selected, *tagger), targets, torch.where(preserve, 5., 1.)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--checkpoint", help="Dedicated S3 prefix for this run")
    arguments = parser.parse_args()
    arguments.output.mkdir(parents=True, exist_ok=True)
    torch.manual_seed(321)
    missing = [name for name in DECISIONS if not (arguments.output / f"{name}.bin").exists()]
    if not missing:
        return
    tagger = load_tagger()
    training = examples(False)
    validation = examples(True)
    for index, name in enumerate(DECISIONS):
        if name not in missing:
            continue
        torch.manual_seed(321 + index)
        print("Encoding", name, flush=True)
        model, report = fit(subset(training, tagger, name), subset(validation, tagger, name))
        print(name, report, flush=True)
        metrics = arguments.output / f"{name}.json"
        metrics.write_text(json.dumps(report, indent=2) + "\n")
        checkpoint = arguments.output / f"{name}.bin"
        checkpoint.write_bytes(model)
        if arguments.checkpoint:
            for file in (metrics, checkpoint):
                subprocess.run(["aws", "s3", "cp", str(file), f"{arguments.checkpoint}/{file.name}",
                                "--only-show-errors"], check=True)


if __name__ == "__main__":
    main()
