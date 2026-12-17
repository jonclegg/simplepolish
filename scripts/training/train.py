#!/usr/bin/env python3
"""Trains the correction model on the pairs from generate.py.

Usage: python3 scripts/training/train.py --work DIRECTORY --store PLACE [options]

DIRECTORY holds pairs.jsonl, verb-form-vocab.txt, a clone of
https://github.com/gotutiyan/gector (MIT) in gector-repo/, and optionally
grammar-rows.jsonl (rows of {"tokens", "tags"} made for v6),
grammar-pairs.jsonl (learners' sentences and their corrections, from
scripts/frozen/build_grammar.py), c4-pairs.jsonl (small corrections of
web text, from c4_pairs.py), realword-pairs.jsonl (real-word phone/autocorrect
typos, from realword_pairs.py), and informal-pairs.jsonl (clean informal
sentences, from scripts/frozen/build_informal.py). PLACE is an s3:// prefix
or a folder; checkpoints and test results are saved there.

The model is RoBERTa-base or RoBERTa-large with three outputs for each word:
  a tag     keep, delete, append a word, change case or verb form (the 5,000
            GECToR tags), or the new tag $SPELL
  a flag    whether the word needs any change
  a word    at a $SPELL word, the word that was meant, from the 50,000-entry
            vocabulary
The word output is also trained to fill in blanked-out words of clean text,
which is what the model could do before training and what scores candidates
for words longer than one vocabulary entry.

A run can be stopped at any moment. It saves its state every few minutes
and when AWS gives notice that a spot machine is being reclaimed, and a new
run with the same PLACE carries on from the last save.
"""
import argparse
import difflib
import functools
import json
import math
import pathlib
import random
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.request

import numpy
import torch
import torch.nn.functional as functional
from huggingface_hub import hf_hub_download
from transformers import AutoConfig, AutoModel, AutoModelForMaskedLM, AutoTokenizer, RobertaConfig

TAGGER = "gotutiyan/gector-roberta-base-5k"  # its tag list and tokenizer; identical to gector-roberta-large-5k
TAGGER_LARGE = "gotutiyan/gector-roberta-large-5k"
SPELL = "$SPELL"
MAXIMUM_PIECES = 128
GRAMMAR_ROW_SHARE = 0.05
LEARNER_SHARE = 0.14  # share of examples that are a learner's real sentence, when grammar-pairs.jsonl is there
C4_SHARE = 0.14  # share that are a small correction of web text, when c4-pairs.jsonl is there
REALWORD_SHARE = 0.16  # share that are real-word autocorrect/QWERTY typos, when realword-pairs.jsonl is there
GRAMMAR_KIND_SHARE = 0.08  # share that are generated pairs with a grammar mistake, on top of their natural share
INFORMAL_SHARE = 0.04  # share that are clean informal sentences taught as $KEEP, when informal-pairs.jsonl is there
GRAMMAR_KINDS = [b'"agreement"', b'"verb form"', b'"article"', b'"missing word"', b'"doubled word"']
BLANK_SHARE = 0.15
BLANK_LOSS_WEIGHT = 0.3  # --blank-weight changes it
BLANK_TEXTS = 0.5  # share of each batch's clean texts that are also used for filling blanks
CLOSE_SPELLING = 0.38  # how alike a typed word and its replacement must be, from 0 to 1
FROZEN = pathlib.Path(__file__).parent.parent / "frozen"


def log(message):
    print(f"[{time.strftime('%H:%M:%S')}] {message}", flush=True)


class Store:
    """Where checkpoints and results are kept: an s3:// prefix or a folder."""

    def __init__(self, place):
        self.place = place.rstrip("/")
        self.remote = place.startswith("s3://")

    def put(self, local, key):
        if self.remote:
            subprocess.run(["aws", "s3", "cp", str(local), f"{self.place}/{key}", "--only-show-errors"], check=True)
        else:
            target = pathlib.Path(self.place) / key
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(local, str(target) + ".partial")
            pathlib.Path(str(target) + ".partial").replace(target)

    def get(self, key, local):
        """Returns False when there is no such object."""
        if self.remote:
            listed = subprocess.run(["aws", "s3", "ls", f"{self.place}/{key}"], capture_output=True, text=True)
            if listed.returncode != 0:
                if listed.returncode == 1 and not listed.stderr.strip():
                    return False
                raise RuntimeError(f"could not check {self.place}/{key}: {listed.stderr.strip()}")
            subprocess.run(["aws", "s3", "cp", f"{self.place}/{key}", str(local), "--only-show-errors"], check=True)
            return True
        source = pathlib.Path(self.place) / key
        if not source.exists():
            return False
        shutil.copyfile(source, local)
        return True


def split_words(line):
    """The word splitting the tagger was first trained with: "don't" is "do" and "n't"."""
    text = line.replace("’", "'").replace("‘", "'").replace("“", '"').replace("”", '"')
    text = re.sub(r"(?<=[A-Za-z0-9])\.(?=[A-Za-z0-9])", "§DOT§", text)
    text = re.sub(r"(?i)([A-Za-z])(n't)\b", r"\1 \2", text)
    text = re.sub(r"(?i)([A-Za-z])('(s|m|re|ve|ll|d))\b", r"\1 \2", text)
    text = re.sub(r"([.,!?;:\"()\[\]])", r" \1 ", text)
    return [word.replace("§DOT§", ".") for word in text.split()]


def join_words(words):
    text = " ".join(words)
    text = re.sub(r"\s+([.,!?;:\)\]%])", r"\1", text)
    text = re.sub(r"([(\[])\s+", r"\1", text)
    text = re.sub(r'"\s+([^"]+?)\s+"', r'"\1"', text)
    text = re.sub(r"\s+'(s|m|re|ve|ll|d)\b", r"'\1", text, flags=re.IGNORECASE)
    return re.sub(r"\s+(n't)\b", r"\1", text, flags=re.IGNORECASE).strip()


GRAMMAR_WORDS = set("""a an the this that these those am is are was were be been being have has had do does did
    can could will would should may might must shall
    i me my he him his she her it its we us our they them their much many who whom which
    in on at to for of with by from about into than then as and or but if so not n't 's 've 're 'm 'll 'd""".split())
SOUND_ALIKE = [{"to", "too", "two"}, {"their", "there"}, {"then", "than"}, {"of", "off"}, {"were", "where"},
               {"your", "you"}, {"its", "it"}, {"whose", "who"}, {"by", "buy", "bye"}, {"for", "four"}, {"our", "are", "hour"}]


def close(typed, meant):
    return difflib.SequenceMatcher(None, typed.lower(), meant.lower(), autojunk=False).ratio() >= CLOSE_SPELLING


def inflect_plural(token):
    lower = token.lower()
    if lower.endswith("y") and len(lower) > 2 and lower[-2] not in "aeiou":
        return token[:-1] + "ies"
    if lower.endswith(("s", "x", "z", "ch", "sh")):
        return token + "es"
    return token + "s"


def inflect_singular(token):
    lower = token.lower()
    if lower.endswith("ies") and len(lower) > 4:
        return token[:-3] + "y"
    if lower.endswith(("sses", "xes", "ches", "shes")):
        return token[:-2]
    if lower.endswith("s") and not lower.endswith("ss") and len(lower) > 2:
        return token[:-1]
    return token


def tag_for(typed, meant, labels, verb_forms, lexicon=None, prefer_replace=False):
    """The tag that turns one word into another, and the word for a $SPELL tag."""
    if typed.lower() == meant.lower():
        for tag, changed in (("$TRANSFORM_CASE_LOWER", typed.lower()), ("$TRANSFORM_CASE_UPPER", typed.upper()),
                             ("$TRANSFORM_CASE_CAPITAL", typed.capitalize())):
            if meant == changed:
                return tag, None
    verb = verb_forms.get(f"{typed}_{meant}") or verb_forms.get(f"{typed.lower()}_{meant.lower()}")
    if verb and f"$TRANSFORM_VERB_{verb.strip()}" in labels:
        return f"$TRANSFORM_VERB_{verb.strip()}", None
    if meant == inflect_plural(typed) and "$TRANSFORM_AGREEMENT_PLURAL" in labels:
        return "$TRANSFORM_AGREEMENT_PLURAL", None
    if meant == inflect_singular(typed) and "$TRANSFORM_AGREEMENT_SINGULAR" in labels:
        return "$TRANSFORM_AGREEMENT_SINGULAR", None
    pair = {typed.lower(), meant.lower()}
    if pair <= GRAMMAR_WORDS and f"$REPLACE_{meant}" in labels and not any(pair <= group for group in SOUND_ALIKE):
        return f"$REPLACE_{meant}", None
    if prefer_replace and lexicon is not None and typed.lower() in lexicon and f"$REPLACE_{meant}" in labels:
        return f"$REPLACE_{meant}", None
    if close(typed, meant):
        return SPELL, meant
    if f"$REPLACE_{meant}" in labels:
        return f"$REPLACE_{meant}", None
    return None, None


def align(typed, meant, labels, verb_forms, lexicon=None, prefer_replace=False):
    """One tag for each typed word, after a $START word, that turns the typed words into the meant ones."""
    tags, words = ["$KEEP"] * (len(typed) + 1), [None] * (len(typed) + 1)
    matcher = difflib.SequenceMatcher(None, typed, meant, autojunk=False)
    for operation, i1, i2, j1, j2 in matcher.get_opcodes():
        if operation == "delete":
            tags[i1 + 1:i2 + 1] = ["$DELETE"] * (i2 - i1)
        elif operation == "insert":
            if f"$APPEND_{meant[j1]}" in labels and tags[i1] == "$KEEP":
                tags[i1] = f"$APPEND_{meant[j1]}"
        elif operation == "replace":
            before, after = typed[i1:i2], meant[j1:j2]
            if len(before) == 2 and len(after) == 1 and "".join(before) == after[0]:
                tags[i1 + 1] = "$MERGE_SPACE"
                continue
            if len(before) == 2 and len(after) == 1 and "-".join(before) == after[0]:
                tags[i1 + 1] = "$MERGE_HYPHEN"
                continue
            if len(before) == len(after):
                for offset in range(len(before)):
                    tag, word = tag_for(before[offset], after[offset], labels, verb_forms, lexicon, prefer_replace)
                    if tag:
                        tags[i1 + 1 + offset], words[i1 + 1 + offset] = tag, word
            elif len(before) > len(after):
                suffix_start = len(before) - len(after)
                found_prefix = [tag_for(typed_word, meant_word, labels, verb_forms, lexicon, prefer_replace)
                                for typed_word, meant_word in zip(before, after)]
                found_suffix = [tag_for(typed_word, meant_word, labels, verb_forms, lexicon, prefer_replace)
                                for typed_word, meant_word in zip(before[suffix_start:], after)]
                prefix_ok = all(tag for tag, _ in found_prefix)
                suffix_ok = all(tag for tag, _ in found_suffix)
                prefix_non_spell = prefix_ok and not any(tag == SPELL for tag, _ in found_prefix)
                suffix_non_spell = suffix_ok and not any(tag == SPELL for tag, _ in found_suffix)
                if suffix_non_spell and not prefix_non_spell:
                    tags[i1 + 1:i1 + 1 + suffix_start] = ["$DELETE"] * suffix_start
                    for offset, (tag, word) in enumerate(found_suffix):
                        tags[i1 + 1 + suffix_start + offset], words[i1 + 1 + suffix_start + offset] = tag, word
                elif prefix_ok:
                    for offset, (tag, word) in enumerate(found_prefix):
                        tags[i1 + 1 + offset], words[i1 + 1 + offset] = tag, word
                    tags[i1 + 1 + len(after):i2 + 1] = ["$DELETE"] * (len(before) - len(after))
                elif suffix_ok:
                    tags[i1 + 1:i1 + 1 + suffix_start] = ["$DELETE"] * suffix_start
                    for offset, (tag, word) in enumerate(found_suffix):
                        tags[i1 + 1 + suffix_start + offset], words[i1 + 1 + suffix_start + offset] = tag, word
            elif len(before) == 1 and "".join(after).replace("'", "").lower() != before[0].lower():
                best = None
                for alike in range(len(after)):
                    tag, word = ("$KEEP", None) if before[0] == after[alike] else tag_for(
                        before[0], after[alike], labels, verb_forms, lexicon, prefer_replace
                    )
                    ahead, behind = after[:alike], after[alike + 1:]
                    fits = tag and len(ahead) <= 1 and len(behind) <= (1 if tag == "$KEEP" else 0) \
                        and all(f"$APPEND_{added}" in labels for added in ahead + behind) and (not ahead or tags[i1] == "$KEEP")
                    if fits:
                        rank = (tag != SPELL, after[alike].lower() == before[0].lower(),
                                difflib.SequenceMatcher(None, before[0].lower(), after[alike].lower()).ratio())
                        if best is None or rank > best[0]:
                            best = (rank, tag, word, ahead, behind)
                if best is not None:
                    _, tag, word, ahead, behind = best
                    tags[i1 + 1], words[i1 + 1] = (f"$APPEND_{behind[0]}", None) if behind else (tag, word)
                    if ahead:
                        tags[i1] = f"$APPEND_{ahead[0]}"
    return tags, words


class Corrector(torch.nn.Module):
    def __init__(self, encoder, label_count, word_head):
        super().__init__()
        size = encoder.config.hidden_size
        self.bert = encoder
        self.label_proj_layer = torch.nn.Linear(size, label_count)
        self.d_proj_layer = torch.nn.Linear(size, 2)
        self.word_dense = word_head.dense
        self.word_layer_norm = word_head.layer_norm
        self.word_bias = torch.nn.Parameter(word_head.bias.detach().clone())

    def encode(self, pieces, mask):
        return self.bert(input_ids=pieces, attention_mask=mask).last_hidden_state

    def words(self, hidden):
        """Scores for every vocabulary entry, sharing the input word table."""
        vectors = self.word_layer_norm(functional.gelu(self.word_dense(hidden)))
        table = self.bert.embeddings.word_embeddings.weight[:self.word_bias.shape[0]]
        return functional.linear(vectors, table, self.word_bias)


def build_model(init, tokenizer, label_count):
    if init == "tiny":
        config = RobertaConfig(vocab_size=50265, hidden_size=64, num_hidden_layers=2, num_attention_heads=2,
                               intermediate_size=128, max_position_embeddings=514, pad_token_id=1, type_vocab_size=1)
        blank_filler = AutoModelForMaskedLM.from_config(config)
        encoder = AutoModel.from_config(config, add_pooling_layer=False)
    elif init in ("roberta-large", "gector-large"):
        blank_filler = AutoModelForMaskedLM.from_pretrained("roberta-large")
        encoder = AutoModel.from_pretrained("roberta-large", add_pooling_layer=False)
    else:
        blank_filler = AutoModelForMaskedLM.from_pretrained("roberta-base")
        encoder = AutoModel.from_pretrained("roberta-base", add_pooling_layer=False)
    encoder.resize_token_embeddings(len(tokenizer))
    model = Corrector(encoder, label_count, blank_filler.lm_head)
    if init in ("gector", "gector-large"):
        from safetensors.torch import load_file
        repo = TAGGER_LARGE if init == "gector-large" else TAGGER
        weights = load_file(hf_hub_download(repo, "model.safetensors"))
        rows = weights.pop("label_proj_layer.weight"), weights.pop("label_proj_layer.bias")
        weights.pop("bert.embeddings.position_ids", None)
        missing, unexpected = model.load_state_dict(weights, strict=False)
        assert not unexpected and all(name.startswith(("word_", "label_proj_layer")) for name in missing), (missing, unexpected)
        with torch.no_grad():
            model.label_proj_layer.weight[:rows[0].shape[0]] = rows[0]
            model.label_proj_layer.bias[:rows[1].shape[0]] = rows[1]
    return model


class IndexedLines:
    """Memory-efficient random access to a large JSONL file via byte offsets."""

    def __init__(self, path):
        self.path = path
        self.file = None
        if not path.exists():
            self.offsets = numpy.empty(0, dtype=numpy.int64)
            return
        offsets, position = [], 0
        with open(path, "rb") as handle:
            for line in handle:
                offsets.append(position)
                position += len(line)
        self.offsets = numpy.array(offsets, dtype=numpy.int64)

    def __len__(self):
        return len(self.offsets)

    def read(self, index):
        if self.file is None:
            self.file = open(self.path, "rb")
        self.file.seek(int(self.offsets[index]))
        return json.loads(self.file.readline())


class Pairs(torch.utils.data.Dataset):
    def __init__(self, work, tokenizer, labels, verb_forms, shares):
        self.path = work / "pairs.jsonl"
        offsets, grammar, position = [], [], 0
        with open(self.path, "rb") as file:
            for line in file:
                if any(kind in line for kind in GRAMMAR_KINDS) and b'"missing space"' not in line:
                    grammar.append(len(offsets))
                offsets.append(position)
                position += len(line)
        self.offsets = numpy.array(offsets, dtype=numpy.int64)
        self.grammar_kind = numpy.array(grammar, dtype=numpy.int64)
        self.grammar_rows = IndexedLines(work / "grammar-rows.jsonl")
        self.learner_pairs = IndexedLines(work / "grammar-pairs.jsonl")
        self.c4_pairs = IndexedLines(work / "c4-pairs.jsonl")
        self.realword_pairs = IndexedLines(work / "realword-pairs.jsonl")
        self.informal_pairs = IndexedLines(work / "informal-pairs.jsonl")
        self.tokenizer, self.labels, self.verb_forms = tokenizer, labels, verb_forms
        self.shares = shares
        lexicon_path = work / "lexicon.tsv"
        if lexicon_path.exists():
            self.lexicon = {line.split("\t", 1)[0].strip().lower() for line in lexicon_path.read_text().splitlines() if line.strip()}
        else:
            print(f"warning: {lexicon_path} missing; prefer_replace disabled so non-word typos stay $SPELL", file=sys.stderr, flush=True)
            self.lexicon = None
        self.file = None

    def __len__(self):
        return len(self.offsets)

    def pair(self, index):
        if self.file is None:
            self.file = open(self.path, "rb")
        self.file.seek(int(self.offsets[index]))
        return json.loads(self.file.readline())

    def __getitem__(self, index):
        rng = random.Random(index)
        clean = None
        roll = rng.random()
        rows_share = self.shares["grammar_rows"] if len(self.grammar_rows) else 0
        learners = self.shares["learner"] if len(self.learner_pairs) else 0
        web = self.shares["c4"] if len(self.c4_pairs) else 0
        realword = self.shares["realword"] if len(self.realword_pairs) else 0
        informal = self.shares["informal"] if len(self.informal_pairs) else 0
        grammar_kind = self.shares["grammar_kind"] if (len(self.learner_pairs) and len(self.grammar_kind)) else 0

        cursor = rows_share
        if rows_share and roll < cursor:
            row = self.grammar_rows.read(rng.randrange(len(self.grammar_rows)))
            typed, tags, words = row["tokens"], row["tags"], [None] * len(row["tokens"])
        else:
            prefer_replace = False
            if roll < (cursor := cursor + learners):
                pair = self.learner_pairs.read(rng.randrange(len(self.learner_pairs)))
                prefer_replace = True
            elif roll < (cursor := cursor + web):
                pair = self.c4_pairs.read(rng.randrange(len(self.c4_pairs)))
                prefer_replace = True
            elif roll < (cursor := cursor + realword):
                pair = self.realword_pairs.read(rng.randrange(len(self.realword_pairs)))
            elif roll < (cursor := cursor + informal):
                pair = self.informal_pairs.read(rng.randrange(len(self.informal_pairs)))
            elif grammar_kind and roll < (cursor := cursor + grammar_kind):
                pair = self.pair(int(rng.choice(self.grammar_kind)))
                prefer_replace = True
            else:
                pair = self.pair(index)
            while "missing space" in pair.get("edits", []):
                index = (index + 1) % len(self)
                pair = self.pair(index)
                prefer_replace = False
            clean = pair["clean"]
            typed = ["$START"] + split_words(pair["noisy"])
            tags, words = align(typed[1:], split_words(clean), self.labels, self.verb_forms, self.lexicon, prefer_replace)
        encoded = self.tokenizer(typed, is_split_into_words=True, truncation=True, max_length=MAXIMUM_PIECES)
        tag_targets, word_targets, previous = [], [], None
        for word in encoded.word_ids():
            first_piece = word is not None and word != previous and word < len(tags)
            tag_targets.append(self.labels.get(tags[word], self.labels["$KEEP"]) if first_piece else -100)
            pieces = self.tokenizer.encode(" " + words[word], add_special_tokens=False) if first_piece and words[word] else []
            word_targets.append(pieces[0] if len(pieces) == 1 else -100)
            previous = word
        return {"pieces": encoded["input_ids"], "tags": tag_targets, "words": word_targets, "clean": clean}


def collate(batch, tokenizer):
    def padded(key, fill):
        length = max(len(row[key]) for row in batch)
        return torch.tensor([row[key] + [fill] * (length - len(row[key])) for row in batch])

    pieces = padded("pieces", tokenizer.pad_token_id)
    result = {"pieces": pieces, "mask": (pieces != tokenizer.pad_token_id).long(),
              "tags": padded("tags", -100), "words": padded("words", -100)}
    clean = [row["clean"] for row in batch if row["clean"]][:int(len(batch) * BLANK_TEXTS)]
    if clean:
        encoded = tokenizer(clean, truncation=True, max_length=MAXIMUM_PIECES, padding=True, return_tensors="pt")
        blanked, mask = encoded["input_ids"].clone(), encoded["attention_mask"]
        chosen = (torch.rand(blanked.shape) < BLANK_SHARE) & (blanked > 3) & (blanked < 50264) & (mask == 1)
        roll = torch.rand(blanked.shape)
        blanked[chosen & (roll < 0.8)] = tokenizer.mask_token_id
        random_pieces = chosen & (roll >= 0.8) & (roll < 0.9)
        blanked[random_pieces] = torch.randint(4, 50263, (int(random_pieces.sum()),))
        result.update({"blanked": blanked, "blank_mask": mask, "blank_at": chosen, "blank_targets": encoded["input_ids"][chosen]})
    return result


class Batches(torch.utils.data.Sampler):
    """The same order of batches every time, so a restarted run carries on where it stopped."""

    def __init__(self, size, batch, first_step, steps):
        self.size, self.batch, self.first_step, self.steps = size, batch, first_step, steps

    def __iter__(self):
        per_pass = self.size // self.batch
        order, current = None, -1
        for step in range(self.first_step, self.steps):
            if step // per_pass != current:
                current = step // per_pass
                order = torch.randperm(self.size, generator=torch.Generator().manual_seed(current)).tolist()
            start = (step % per_pass) * self.batch
            yield order[start:start + self.batch]

    def __len__(self):
        return self.steps - self.first_step


@torch.no_grad()
def correct(model, tokenizer, labels, apply_tags, texts, device, passes=3, batch=64, amp_dtype=torch.float16):
    """Corrects each text with the model alone: no spell checker and no rules."""
    names = {index: name for name, index in labels.items()}
    current = [["$START"] + split_words(text) for text in texts]
    active = list(range(len(texts)))
    for _ in range(passes):
        changed = []
        for start in range(0, len(active), batch):
            group = active[start:start + batch]
            encoded = tokenizer([current[at] for at in group], is_split_into_words=True, truncation=True,
                                max_length=MAXIMUM_PIECES, padding=True, return_tensors="pt").to(device)
            with torch.autocast(device_type=device, dtype=amp_dtype, enabled=device == "cuda"):
                hidden = model.encode(encoded["input_ids"], encoded["attention_mask"])
                tag_scores = model.label_proj_layer(hidden).argmax(-1).cpu()
            for row, at in enumerate(group):
                tags, previous = [], None
                for position, word in enumerate(encoded.word_ids(row)):
                    if word is None or word == previous:
                        continue
                    previous = word
                    tag = names[int(tag_scores[row, position])]
                    if tag == SPELL:
                        typed, tag = current[at][word], "$KEEP"
                        with torch.autocast(device_type=device, dtype=amp_dtype, enabled=device == "cuda"):
                            best = model.words(hidden[row, position]).topk(20).indices.tolist()
                        for piece in best:
                            candidate = tokenizer.decode([piece])
                            if candidate.startswith(" ") and candidate.strip().isalpha() and close(typed, candidate.strip()):
                                tag = f"$REPLACE_{candidate.strip()}" if candidate.strip() != typed else "$KEEP"
                                break
                    tags.append(tag)
                if any(tag != "$KEEP" for tag in tags):
                    edited = [word for word in apply_tags([current[at]], [tags])[0] if word]
                    if edited != current[at]:
                        current[at] = edited
                        changed.append(at)
        active = changed
        if not active:
            break
    return [join_words(words[1:]) for words in current]


def test(model, tokenizer, labels, apply_tags, device, limit, work, store, step, amp_dtype=torch.float16):
    for name in ("tuning", "grammar-tuning", "informal-tuning"):
        filename = "spelling-tuning.json" if name == "tuning" else f"{name}.json"
        named = FROZEN / filename
        if not named.exists():
            continue
        cases = json.loads(named.read_text())
        model.eval()
        outputs = correct(model, tokenizer, labels, apply_tags,
                          [case["input"] for case in (cases[:limit] if limit else cases)],
                          device, amp_dtype=amp_dtype)
        model.train()
        outputs += [case["input"] for case in cases[len(outputs):]]
        path = work / f"{name}-step-{step}.json"
        path.write_text(json.dumps(outputs))
        score = subprocess.run([sys.executable, str(FROZEN / "score.py"), str(path), "--cases", str(named)],
                               capture_output=True, text=True, check=True).stdout
        (work / f"{name}-step-{step}.txt").write_text(score)
        log(f"{name} set at step {step}:\n{score}")
        store.put(path, f"results/{name}-step-{step}.json")
        store.put(work / f"{name}-step-{step}.txt", f"results/{name}-step-{step}.txt")


def watch_for_reclaim(stop):
    """AWS gives two minutes' notice before taking a spot machine back."""
    def metadata(path, headers):
        request = urllib.request.Request(f"http://169.254.169.254/latest/{path}", headers=headers,
                                         method="PUT" if path == "api/token" else "GET")
        return urllib.request.urlopen(request, timeout=2).read().decode()

    while not stop.is_set():
        try:
            token = metadata("api/token", {"X-aws-ec2-metadata-token-ttl-seconds": "60"})
            metadata("meta-data/spot/instance-action", {"X-aws-ec2-metadata-token": token})
            log("AWS is reclaiming this machine")
            stop.set()
        except OSError:
            time.sleep(5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", type=pathlib.Path, required=True)
    parser.add_argument("--store", required=True)
    parser.add_argument("--init", choices=["roberta-base", "gector", "roberta-large", "gector-large", "tiny"], default="roberta-base")
    parser.add_argument("--steps", type=int, default=60000)
    parser.add_argument("--batch", type=int, default=64)
    parser.add_argument("--grad-accum", type=int, default=1)
    parser.add_argument("--rate", type=float, default=4e-5)
    parser.add_argument("--test-every", type=int, default=5000)
    parser.add_argument("--test-limit", type=int, default=0)
    parser.add_argument("--save-minutes", type=float, default=10)
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--blank-weight", type=float, default=BLANK_LOSS_WEIGHT)
    parser.add_argument("--c4-share", type=float, default=C4_SHARE)
    parser.add_argument("--realword-share", type=float, default=REALWORD_SHARE)
    parser.add_argument("--learner-share", type=float, default=LEARNER_SHARE)
    parser.add_argument("--informal-share", type=float, default=INFORMAL_SHARE)
    parser.add_argument("--start-from", help="weights.pt of an earlier run, an s3:// address or a path, to carry on training from")
    arguments = parser.parse_args()
    assert arguments.grad_accum > 0, f"--grad-accum must be positive, got {arguments.grad_accum}"
    work, store = arguments.work, Store(arguments.store)
    if store.get("done.json", work / "done.json"):
        log("this run already finished")
        return
    sys.path.insert(0, str(work / "gector-repo" / "src"))
    from gector.predict import edit_src_by_tags, load_verb_dict
    verb_forms, verb_decode = load_verb_dict(str(work / "verb-form-vocab.txt"))

    def apply_tags(words, tags):
        return edit_src_by_tags(words, tags, verb_forms, verb_decode)

    device = "cuda" if torch.cuda.is_available() else "mps" if torch.backends.mps.is_available() else "cpu"
    use_bf16 = device == "cuda" and torch.cuda.is_bf16_supported()
    amp_dtype = torch.bfloat16 if use_bf16 else torch.float16
    tokenizer = AutoTokenizer.from_pretrained(TAGGER, add_prefix_space=True)
    labels = dict(AutoConfig.from_pretrained(TAGGER).label2id)
    labels[SPELL] = len(labels)
    model = build_model(arguments.init, tokenizer, len(labels)).to(device)
    optimizer = torch.optim.AdamW(model.parameters(), lr=arguments.rate, weight_decay=0.01)
    warmup = min(2000, arguments.steps // 10)
    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lambda step: (step + 1) / warmup if step < warmup else
                                                  0.5 * (1 + math.cos(math.pi * (step - warmup) / max(1, arguments.steps - warmup))))
    scaler = torch.amp.GradScaler(enabled=(device == "cuda" and not use_bf16))
    run_signature = [arguments.init, arguments.steps, arguments.batch, arguments.grad_accum, arguments.rate]
    step = 0
    if store.get("checkpoint/latest.pt", work / "latest.pt"):
        saved = torch.load(work / "latest.pt", map_location=device)
        assert saved["arguments"] == run_signature, f"a different run is saved here: {saved['arguments']} vs {run_signature}"
        model.load_state_dict(saved["model"])
        optimizer.load_state_dict(saved["optimizer"])
        scheduler.load_state_dict(saved["scheduler"])
        if scaler.is_enabled() and saved.get("scaler"):
            scaler.load_state_dict(saved["scaler"])
        step = saved["step"]
        log(f"carrying on from step {step}")
    elif arguments.start_from:
        if arguments.start_from.startswith("s3://"):
            subprocess.run(["aws", "s3", "cp", arguments.start_from, str(work / "start.pt"), "--only-show-errors"], check=True)
        model.load_state_dict(torch.load(work / "start.pt" if arguments.start_from.startswith("s3://") else arguments.start_from,
                                         map_location=device))
        log(f"starting from {arguments.start_from}")

    def save(milestone=False):
        torch.save({"model": model.state_dict(), "optimizer": optimizer.state_dict(), "scheduler": scheduler.state_dict(),
                    "scaler": scaler.state_dict(), "step": step, "arguments": run_signature}, work / "latest.pt")
        store.put(work / "latest.pt", "checkpoint/latest.pt")
        if milestone:
            snapshot = work / f"weights-step-{step}.pt"
            torch.save(model.state_dict(), snapshot)
            store.put(snapshot, f"checkpoints/step-{step}.pt")
            snapshot.unlink(missing_ok=True)
        log(f"saved at step {step}" + (" (milestone weights uploaded)" if milestone else ""))

    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    if store.remote:
        threading.Thread(target=watch_for_reclaim, args=(stop,), daemon=True).start()
    shares = {
        "grammar_rows": GRAMMAR_ROW_SHARE,
        "learner": arguments.learner_share,
        "c4": arguments.c4_share,
        "realword": arguments.realword_share,
        "informal": arguments.informal_share,
        "grammar_kind": GRAMMAR_KIND_SHARE,
    }
    total_share = sum(shares.values())
    assert 0 <= total_share < 1.0, f"auxiliary dataset shares must sum to < 1.0, got {total_share:.3f}"
    pairs = Pairs(work, tokenizer, labels, verb_forms, shares)
    log(f"{len(pairs):,} pairs ({len(pairs.grammar_kind):,} grammar), {len(pairs.grammar_rows):,} grammar rows, "
        f"{len(pairs.learner_pairs):,} learners, {len(pairs.c4_pairs):,} C4, {len(pairs.realword_pairs):,} realword, "
        f"{len(pairs.informal_pairs):,} informal | {sum(p.numel() for p in model.parameters()):,} params | "
        f"device={device} dtype={amp_dtype} batch={arguments.batch}x{arguments.grad_accum}")
    if step == 0:
        test(model, tokenizer, labels, apply_tags, device, arguments.test_limit, work, store, step, amp_dtype=amp_dtype)

    micro_step_start = step * arguments.grad_accum
    total_micro_steps = arguments.steps * arguments.grad_accum
    loader = torch.utils.data.DataLoader(
        pairs,
        batch_sampler=Batches(len(pairs), arguments.batch, micro_step_start, total_micro_steps),
        num_workers=arguments.workers,
        collate_fn=functools.partial(collate, tokenizer=tokenizer),
    )
    model.train()
    optimizer.zero_grad(set_to_none=True)
    last_save, started, losses = time.time(), time.time(), []
    micro = 0
    accum_losses = [0.0, 0.0, 0.0, 0.0]
    for batch in loader:
        batch = {key: value.to(device) for key, value in batch.items()}
        with torch.autocast(device_type=device, dtype=amp_dtype, enabled=device == "cuda"):
            hidden = model.encode(batch["pieces"], batch["mask"])
            tag_scores = model.label_proj_layer(functional.dropout(hidden, 0.1))
            tag_loss = functional.cross_entropy(tag_scores.flatten(0, 1), batch["tags"].flatten(), ignore_index=-100, label_smoothing=0.05)
            wrong = torch.where(batch["tags"] == -100, -100, (batch["tags"] != labels["$KEEP"]).long())
            flag_loss = functional.cross_entropy(model.d_proj_layer(hidden).flatten(0, 1), wrong.flatten(), ignore_index=-100)
            at = batch["words"] != -100
            word_loss = functional.cross_entropy(model.words(hidden[at]), batch["words"][at]) if at.any() else hidden.sum() * 0
            blank_loss = hidden.sum() * 0
            if "blanked" in batch and batch["blank_at"].any():
                filled = model.words(model.encode(batch["blanked"], batch["blank_mask"])[batch["blank_at"]])
                blank_loss = functional.cross_entropy(filled, batch["blank_targets"])
            loss = (tag_loss + flag_loss + word_loss + arguments.blank_weight * blank_loss) / arguments.grad_accum
        scaler.scale(loss).backward()
        accum_losses[0] += tag_loss.item() / arguments.grad_accum
        accum_losses[1] += flag_loss.item() / arguments.grad_accum
        accum_losses[2] += word_loss.item() / arguments.grad_accum
        accum_losses[3] += blank_loss.item() / arguments.grad_accum
        micro += 1
        if micro < arguments.grad_accum:
            continue
        scaler.unscale_(optimizer)
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        scaler.step(optimizer)
        scaler.update()
        optimizer.zero_grad(set_to_none=True)
        scheduler.step()
        step += 1
        losses.append(accum_losses)
        accum_losses = [0.0, 0.0, 0.0, 0.0]
        micro = 0
        if step % 100 == 0 or step == arguments.steps:
            tag, flag, word, blank = numpy.mean(losses, axis=0)
            log(f"step {step}/{arguments.steps} tag {tag:.3f} flag {flag:.3f} word {word:.3f} blank {blank:.3f} "
                f"{len(losses) / max(0.01, time.time() - started):.2f} steps/s")
            losses, started = [], time.time()
        if stop.is_set():
            save()
            log("stopped before the end; start again to carry on")
            sys.exit(75)
        if step % arguments.test_every == 0 or step == arguments.steps:
            save(milestone=True)
            last_save = time.time()
            test(model, tokenizer, labels, apply_tags, device, arguments.test_limit, work, store, step, amp_dtype=amp_dtype)
            started = time.time()
        elif time.time() - last_save > arguments.save_minutes * 60:
            save()
            last_save = time.time()
    torch.save(model.state_dict(), work / "weights.pt")
    store.put(work / "weights.pt", "final/weights.pt")
    (work / "done.json").write_text(json.dumps({"steps": step}))
    store.put(work / "done.json", "done.json")
    log("finished")


if __name__ == "__main__":
    main()
