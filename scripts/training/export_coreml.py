#!/usr/bin/env python3
"""Exports trained correction model weights to the bundle the app loads.

Usage: python3 scripts/training/export_coreml.py WEIGHTS OUTPUT_DIRECTORY --assets BUNDLE --ranker RANKER.json [options]

WEIGHTS is the state dict train.py saves (final/weights.pt). Supports both
RoBERTa-base (12 layers, hidden 768) and RoBERTa-large (24 layers, hidden
1024), auto-detected from the weights. Written into OUTPUT_DIRECTORY (with
default --name simplepolish-edittagger-v9):
  simplepolish-edittagger-v9/           the bundle with the uncompiled model
  simplepolish-edittagger-v9-compiled/  the same with the model compiled, which
                                        EditTaggerRunner and run-english load
  simplepolish-edittagger-v9.aar        the archive the app downloads

The Core ML model holds the encoder layers, the tag and flag outputs and the
word output's dense layer, quantized via --quant (int8, int6, or float16), at
a fixed length of 128 pieces so the Neural Engine compiles one plan. The word
table stays outside the model as 16-bit floats that the app memory-maps, for
looking up the input pieces and for scoring candidate words.
"""
import argparse
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys

import coremltools
import coremltools.optimize.coreml as coreml_optimize
import numpy
import torch
import torch.nn.functional as functional
from transformers import AutoConfig, AutoModel, AutoModelForMaskedLM, AutoTokenizer, RobertaConfig

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import train

NAME = "simplepolish-edittagger-v9"
SEQUENCE_LENGTH = 128
WORD_COUNT = 50265  # vocabulary entries the word output can name; the table has one more row, $START
HERE = pathlib.Path(__file__).parent
COPIED = ["vocab.json", "merges.txt", "lexicon.tsv", "verb_forms.tsv"]
RANKER_NUMBERS = 43  # what SpellingDecision.swift computes for a candidate
MODEL_CANDIDATES = 100  # as combine.py: how many of the word output's likeliest words are candidates


class Core(torch.nn.Module):
    """What runs inside Core ML: everything in Corrector except the word table."""

    def __init__(self, model):
        super().__init__()
        self.hidden_size = model.bert.config.hidden_size
        self.num_heads = model.bert.config.num_attention_heads
        self.head_dim = self.hidden_size // self.num_heads
        self.scale = self.head_dim ** -0.5
        self.embedding_norm = model.bert.embeddings.LayerNorm
        self.layers = model.bert.encoder.layer
        self.flag = model.d_proj_layer
        self.tag = model.label_proj_layer
        self.word_dense = model.word_dense
        self.word_layer_norm = model.word_layer_norm

    def forward(self, token_embeds, attention_mask):
        hidden = self.embedding_norm(token_embeds)
        blocked = (1.0 - attention_mask).unsqueeze(1).unsqueeze(2) * -10000.0
        for layer in self.layers:
            attention = layer.attention.self
            query = attention.query(hidden).reshape(1, -1, self.num_heads, self.head_dim).transpose(1, 2)
            key = attention.key(hidden).reshape(1, -1, self.num_heads, self.head_dim).transpose(1, 2)
            value = attention.value(hidden).reshape(1, -1, self.num_heads, self.head_dim).transpose(1, 2)
            weights = torch.softmax(torch.matmul(query, key.transpose(-1, -2)) * self.scale + blocked, dim=-1)
            mixed = torch.matmul(weights, value).transpose(1, 2).reshape(1, -1, self.hidden_size)
            attended = layer.attention.output.LayerNorm(layer.attention.output.dense(mixed) + hidden)
            hidden = layer.output.LayerNorm(layer.output.dense(functional.gelu(layer.intermediate.dense(attended))) + attended)
        return self.tag(hidden), self.flag(hidden), self.word_layer_norm(functional.gelu(self.word_dense(hidden)))


def load_model(weights):
    state = torch.load(weights, map_location="cpu")
    label_count = state["label_proj_layer.bias"].shape[0]
    hidden_size = state["bert.embeddings.word_embeddings.weight"].shape[1]
    if hidden_size == 1024:
        shape = dict(hidden_size=1024, num_hidden_layers=24, num_attention_heads=16, intermediate_size=4096,
                     max_position_embeddings=514, pad_token_id=1, type_vocab_size=1, layer_norm_eps=1e-5)
    elif hidden_size == 768:
        shape = dict(hidden_size=768, num_hidden_layers=12, num_attention_heads=12, intermediate_size=3072,
                     max_position_embeddings=514, pad_token_id=1, type_vocab_size=1, layer_norm_eps=1e-5)
    else:
        raise ValueError(f"unsupported hidden_size {hidden_size}")
    encoder = AutoModel.from_config(RobertaConfig(vocab_size=WORD_COUNT + 1, **shape), add_pooling_layer=False)
    word_head = AutoModelForMaskedLM.from_config(RobertaConfig(vocab_size=WORD_COUNT, **shape)).lm_head
    model = train.Corrector(encoder, label_count, word_head)
    model.load_state_dict(state)
    return model.eval()


def folder_megabytes(folder):
    return sum(file.stat().st_size for file in folder.rglob("*") if file.is_file()) / 2**20


def export(model, assets, ranker, output, quant="int8", bundle_name=NAME):
    hidden_size = model.bert.config.hidden_size
    bundle, compiled = output / bundle_name, output / f"{bundle_name}-compiled"
    for folder in (bundle, compiled):
        assert not assets.resolve().is_relative_to(folder.resolve()), f"--assets is inside {folder}, which this export replaces"
        if folder.exists():
            shutil.rmtree(folder)
    bundle.mkdir(parents=True)

    embeddings = model.bert.embeddings
    assert embeddings.word_embeddings.weight.shape == (WORD_COUNT + 1, hidden_size) and model.word_bias.shape == (WORD_COUNT,)
    (bundle / "word_embeddings.fp16").write_bytes(embeddings.word_embeddings.weight.detach().numpy().astype(numpy.float16).tobytes())
    (bundle / "position_embeddings.fp16").write_bytes(embeddings.position_embeddings.weight.detach().numpy().astype(numpy.float16).tobytes())
    (bundle / "token_type_zero.fp16").write_bytes(embeddings.token_type_embeddings.weight[0].detach().numpy().astype(numpy.float16).tobytes())
    (bundle / "mlm_decoder_bias.fp32").write_bytes(model.word_bias.detach().numpy().astype(numpy.float32).tobytes())

    for name in COPIED:
        shutil.copyfile(assets / name, bundle / name)
    tags = [tag for tag in json.loads((assets / "edit_tags.json").read_text()) if tag != train.SPELL] + [train.SPELL]
    assert len(tags) == model.label_proj_layer.out_features, "the weights were trained with a different tag list"
    (bundle / "edit_tags.json").write_text(json.dumps(tags))
    saved = json.loads(ranker.read_text())
    assert isinstance(saved["bar"], float) \
        and saved.get("pre_nets") and all(len(net["a_weight"][0]) == RANKER_NUMBERS for net in saved["pre_nets"]) \
        and saved.get("nets") and all(len(net["a_weight"][0]) == RANKER_NUMBERS for net in saved["nets"]), \
        f"{ranker} is not a two-stage scoring network over {RANKER_NUMBERS} numbers"
    shutil.copyfile(ranker, bundle / "spelling_ranker.json")

    core = Core(model).eval()
    with torch.no_grad():
        traced = torch.jit.trace(core, (torch.randn(1, SEQUENCE_LENGTH, hidden_size), torch.ones(1, SEQUENCE_LENGTH)))
    converted = coremltools.convert(
        traced,
        inputs=[coremltools.TensorType(name="token_embeds", shape=(1, SEQUENCE_LENGTH, hidden_size), dtype=numpy.float16),
                coremltools.TensorType(name="attention_mask", shape=(1, SEQUENCE_LENGTH), dtype=numpy.float16)],
        outputs=[coremltools.TensorType(name="logits_labels", dtype=numpy.float16),
                 coremltools.TensorType(name="logits_d", dtype=numpy.float16),
                 coremltools.TensorType(name="mlm_vec", dtype=numpy.float16)],
        minimum_deployment_target=coremltools.target.iOS17,
        compute_precision=coremltools.precision.FLOAT16,
        compute_units=coremltools.ComputeUnit.CPU_AND_NE,
    )
    if quant == "int8":
        eight_bit = coreml_optimize.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel")
        converted = coreml_optimize.linear_quantize_weights(converted, coreml_optimize.OptimizationConfig(global_config=eight_bit))
    elif quant == "int6":
        six_bit = coreml_optimize.OpPalettizerConfig(mode="kmeans", nbits=6, granularity="per_tensor")
        converted = coreml_optimize.palettize_weights(converted, coreml_optimize.OptimizationConfig(global_config=six_bit))
    elif quant != "float16":
        raise ValueError(f"unsupported quant mode: {quant}")
    package = bundle / "SimplePolishEditTagger.mlpackage"
    converted.save(str(package))

    archive = output / f"{bundle_name}.aar"
    archive.unlink(missing_ok=True)
    subprocess.run(["aa", "archive", "-d", str(bundle), "-o", str(archive), "-a", "lzfse"], check=True)

    shutil.copytree(bundle, compiled, ignore=shutil.ignore_patterns("*.mlpackage"))
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(compiled)], check=True, stdout=subprocess.DEVNULL)

    print(f"bundle to run        {compiled}  {folder_megabytes(compiled):.1f} MB (hidden={hidden_size}, quant={quant})")
    print(f"archive to download  {archive}  {archive.stat().st_size:,} bytes, "
          f"SHA-256 {hashlib.sha256(archive.read_bytes()).hexdigest()}")
    return package, bundle


def verify(model, package, bundle, count):
    """Compares the exported model, run as the app runs it, with PyTorch."""
    hidden_size = model.bert.config.hidden_size
    cases = json.loads((HERE.parent / "frozen" / "spelling-tuning.json").read_text())
    cases = cases[::max(1, len(cases) // count)][:count]
    tokenizer = AutoTokenizer.from_pretrained(train.TAGGER, add_prefix_space=True)
    labels = dict(AutoConfig.from_pretrained(train.TAGGER).label2id)
    labels[train.SPELL] = len(labels)
    tags = json.loads((bundle / "edit_tags.json").read_text())
    assert labels == {tag: index for index, tag in enumerate(tags)}, "edit_tags.json is not the tag list the model was trained with"
    exported = coremltools.models.MLModel(str(package), compute_units=coremltools.ComputeUnit.CPU_AND_NE)
    table = numpy.frombuffer((bundle / "word_embeddings.fp16").read_bytes(), dtype=numpy.float16).reshape(-1, hidden_size).astype(numpy.float32)
    positions = numpy.frombuffer((bundle / "position_embeddings.fp16").read_bytes(), dtype=numpy.float16).reshape(-1, hidden_size).astype(numpy.float32)
    kind = numpy.frombuffer((bundle / "token_type_zero.fp16").read_bytes(), dtype=numpy.float16).astype(numpy.float32)
    bias = numpy.frombuffer((bundle / "mlm_decoder_bias.fp32").read_bytes(), dtype=numpy.float32)
    spell = model.label_proj_layer.out_features - 1
    words = same_tag = same_flag = spell_words = same_first = same_five = same_order = 0
    moved = []
    for case in cases:
        encoded = tokenizer([["$START"] + train.split_words(case["input"])], is_split_into_words=True, truncation=True,
                            max_length=SEQUENCE_LENGTH, return_tensors="pt")
        pieces = encoded["input_ids"][0]
        with torch.no_grad():
            hidden = model.encode(encoded["input_ids"], encoded["attention_mask"])[0]
            wanted_tags = model.label_proj_layer(hidden).argmax(-1)
            wanted_flags = model.d_proj_layer(hidden).argmax(-1)
            wanted_scores = torch.log_softmax(model.words(hidden), -1).numpy()
        piece_ids = numpy.full(SEQUENCE_LENGTH, tokenizer.pad_token_id)
        piece_ids[:len(pieces)] = pieces.numpy()
        position_ids = numpy.ones(SEQUENCE_LENGTH, dtype=numpy.int64)
        position_ids[:len(pieces)] = numpy.arange(len(pieces)) + 2
        mask = numpy.zeros((1, SEQUENCE_LENGTH), dtype=numpy.float32)
        mask[0, :len(pieces)] = 1
        result = exported.predict({"token_embeds": (table[piece_ids] + positions[position_ids] + kind)[None].astype(numpy.float32),
                                   "attention_mask": mask})
        previous = None
        for position, word in enumerate(encoded.word_ids(0)):
            if word is None or word == previous:
                continue
            previous = word
            words += 1
            same_tag += int(result["logits_labels"][0, position].argmax()) == int(wanted_tags[position])
            same_flag += int(result["logits_d"][0, position].argmax()) == int(wanted_flags[position])
            if int(wanted_tags[position]) != spell:
                continue
            found_scores = table[:WORD_COUNT] @ result["mlm_vec"][0, position].astype(numpy.float32) + bias
            found_scores -= found_scores.max() + numpy.log(numpy.exp(found_scores - found_scores.max()).sum())
            wanted_order = numpy.argsort(-wanted_scores[position])[:MODEL_CANDIDATES]
            found_five, wanted_five = numpy.argsort(-found_scores)[:5].tolist(), wanted_order[:5].tolist()
            spell_words += 1
            same_first += found_five[0] == wanted_five[0]
            same_five += set(found_five) == set(wanted_five)
            same_order += found_five == wanted_five
            moved.append(numpy.abs(found_scores[wanted_order] - wanted_scores[position][wanted_order]))
    print(f"compared with PyTorch on {len(cases)} sentences:")
    print(f"  same tag: {same_tag:,} of {words:,} words ({100 * same_tag / words:.2f}%)")
    print(f"  same error flag: {same_flag:,} of {words:,} words ({100 * same_flag / words:.2f}%)")
    if not spell_words:
        print("  no word is tagged $SPELL, so the word output was not compared")
        return
    print(f"  at the {spell_words} words PyTorch tags $SPELL, the word output has")
    for label, count in (("the same likeliest word", same_first), ("the same five likeliest words", same_five),
                         ("the same five in the same order", same_order)):
        print(f"    {label}: {count} ({100 * count / spell_words:.1f}%)")
    moved = numpy.concatenate(moved)
    print(f"    scores of the {MODEL_CANDIDATES} likeliest words moved by {moved.mean():.3f} on average, "
          f"{numpy.percentile(moved, 95):.3f} at the 95th percentile")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("weights", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("--assets", type=pathlib.Path, required=True,
                        help="an earlier bundle to copy the tokenizer, word list and verb table from")
    parser.add_argument("--ranker", type=pathlib.Path, required=True,
                        help="the scoring network fit_ranker.py fitted for these weights")
    parser.add_argument("--name", default=NAME, help=f"bundle and archive base name (default: {NAME})")
    parser.add_argument("--quant", choices=["int8", "int6", "float16"], default="int8",
                        help="weight quantization mode (default: int8)")
    parser.add_argument("--float16", action="store_true", help="keep 16-bit weights instead of 8-bit")
    parser.add_argument("--verify", type=int, default=200, help="how many tuning-set sentences to compare with PyTorch; 0 for none")
    arguments = parser.parse_args()
    quant = "float16" if arguments.float16 else arguments.quant
    for name in COPIED + ["edit_tags.json"]:
        assert (arguments.assets / name).exists(), f"{arguments.assets} has no {name}"
    model = load_model(arguments.weights)
    package, bundle = export(model, arguments.assets, arguments.ranker, arguments.output, quant=quant, bundle_name=arguments.name)
    if arguments.verify:
        verify(model, package, bundle, arguments.verify)


if __name__ == "__main__":
    main()
