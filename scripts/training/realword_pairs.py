#!/usr/bin/env python3
"""Generates realistic real-word typo pairs from clean sentences.

Usage:
  python3 scripts/training/realword_pairs.py LEXICON.tsv OUT.jsonl INPUT.jsonl [INPUT2.jsonl ...] [--max-sentences N]

Reads clean sentences (`pair["clean"]`) from one or more JSONL files (such as
pairs.jsonl or c4-pairs.jsonl), deduplicates them, excludes all held-out,
tuning, and fitting words and sentences, and corrupts 1-2 ordinary content
words into DIFFERENT real English words that people and phone autocorrect
actually produce:
  1. QWERTY 1-key neighbor real words   ("cash" -> "case", "can" -> "cab")
  2. 1-edit real words                  ("from" -> "form", "quiet" -> "quite")
  3. Same-prefix autocorrect real words ("regarding" -> "recording", "middle" -> "mode")

Same-lemma inflections ("walk" <-> "walks") and closed-class swaps that stay
grammatically ambiguous ("this" <-> "that", "his" <-> "her") are excluded so
the model is never taught to rewrite valid text. 25% of emitted rows are left
clean ($KEEP) to reinforce precision on valid real words.
"""
import argparse
import collections
import difflib
import hashlib
import json
import pathlib
import random
import re

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
TOKEN = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
CLEAN_SHARE = 0.25

# Closed-class words where swapping to another real word is often still a valid
# different sentence rather than an unambiguous typing error.
SKIP_WORDS = set("""
    the and for that this with from have they them their there these those
    what when where which while who whom whose will would could should shall
    your you his her hers our ours its into onto over under after before
    about above below between among through during without within since until
    because although though unless whether than then also just only even very
    much many more most some any every each other another such both either
    neither none all few several own same next last first second third
    one two three four five six seven eight nine ten
    here now today yesterday tomorrow always never often sometimes usually
    good bad big small long short old new young high low early late
    man men woman women boy girl day days year years time times
    may might must can did does done was were are been being had has
    not nor but yet
""".split())

# Always allow the highest-frequency real-word phone typos even if short.
ALWAYS_ALLOW_PAIRS = {
    "from": ["form"],
    "form": ["from"],
    "cash": ["case"],
    "case": ["cash"],
    "can": ["cab"],
    "than": ["then"],
    "then": ["than"],
    "quiet": ["quite"],
    "quite": ["quiet"],
    "their": ["there"],
    "there": ["their"],
    "were": ["where"],
    "where": ["were"],
    "affect": ["effect"],
    "effect": ["affect"],
    "lose": ["loose"],
    "loose": ["lose"],
    "weather": ["whether"],
    "whether": ["weather"],
    "passed": ["past"],
    "past": ["passed"],
    "advice": ["advise"],
    "advise": ["advice"],
    "accept": ["except"],
    "except": ["accept"],
    "trail": ["trial"],
    "trial": ["trail"],
    "angle": ["angel"],
    "angel": ["angle"],
    "casual": ["causal"],
    "causal": ["casual"],
}


def qwerty_neighbors():
    neighbors = {}
    for row_index, keys in enumerate(ROWS):
        for column, key in enumerate(keys):
            near = set()
            for col in (column - 1, column + 1):
                if 0 <= col < len(keys):
                    near.add(keys[col])
            for other_row in (row_index - 1, row_index + 1):
                if 0 <= other_row < len(ROWS):
                    for col in (column - 1, column, column + 1):
                        if 0 <= col < len(ROWS[other_row]):
                            near.add(ROWS[other_row][col])
            neighbors[key] = sorted(near)
    return neighbors


def load_held_out():
    held_words, held_sentences = set(), set()
    for split in ("held-out", "tuning", "fitting"):
        words_file = FROZEN / f"{split}-words.txt"
        assert words_file.exists(), f"missing frozen held-out word list: {words_file}"
        held_words.update(line.strip().lower() for line in words_file.read_text().splitlines() if line.strip())
        sentences_file = FROZEN / f"{split}-sentences.txt"
        assert sentences_file.exists(), f"missing frozen held-out sentence list: {sentences_file}"
        held_sentences.update(line.strip().lower() for line in sentences_file.read_text().splitlines() if line.strip())
    for name in ("spelling-frozen.json", "spelling-tuning.json", "spelling-fitting.json",
                 "informal-frozen.json", "informal-tuning.json", "informal-fitting.json"):
        path = FROZEN / name
        assert path.exists(), f"missing frozen evaluation set: {path}"
        for row in json.loads(path.read_text()):
            held_sentences.add(row["input"].strip().lower())
            held_sentences.add(row["expected"].strip().lower())
    assert held_words and held_sentences, "frozen held-out word/sentence lists must be non-empty"
    return held_words, held_sentences


def load_common_words(lexicon_path):
    """Returns dict of common lowercase alphabetic words -> log10 frequency."""
    words = {}
    for line in pathlib.Path(lexicon_path).read_text().splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        word = parts[0].strip().lower()
        if not word.isalpha() or len(word) < 3:
            continue
        frequency = float(parts[1])
        if frequency >= 3.5:
            words[word] = frequency
    return words


def same_stem(first, second):
    """Conservative inflection/stem guard so we don't swap singular/plural or tenses."""
    if first == second:
        return True
    shorter, longer = (first, second) if len(first) <= len(second) else (second, first)
    if longer.startswith(shorter) and longer[len(shorter):] in ("s", "es", "ed", "d", "ing", "er", "est", "ly", "y"):
        return True
    if len(shorter) >= 4 and shorter[:-1] == longer[:len(shorter) - 1]:
        tail_a, tail_b = shorter[len(shorter) - 1:], longer[len(shorter) - 1:]
        if {tail_a, tail_b} <= {"y", "ies", "ied", "ier", "iest", "e", "ed", "es", "ing", "er", "est"}:
            return True
    return False


def build_confusion_tables(common_words, held_words):
    """Builds 3 real-word confusion tables for every eligible target word."""
    neighbors = qwerty_neighbors()
    vocab = set(common_words)
    # Only use well-known words as replacement noise so autocorrect/typos look real.
    frequent = {word for word, frequency in common_words.items() if frequency >= 4.2}

    by_prefix2 = collections.defaultdict(list)
    for word in sorted(frequent):
        if len(word) >= 4:
            by_prefix2[word[:2]].append(word)

    qwerty_map = {}
    edit1_map = {}
    prefix_map = {}

    for word in sorted(vocab):
        if word in held_words:
            continue
        if word in SKIP_WORDS and word not in ALWAYS_ALLOW_PAIRS:
            continue
        if word in ALWAYS_ALLOW_PAIRS:
            allowed = [candidate for candidate in ALWAYS_ALLOW_PAIRS[word] if candidate not in held_words]
            if allowed:
                qwerty_map[word] = allowed
            continue

        # 1. QWERTY 1-key neighbor real words
        qwerty_candidates = set()
        for index, character in enumerate(word):
            for near in neighbors.get(character, ()):
                candidate = word[:index] + near + word[index + 1:]
                if candidate in frequent and not same_stem(word, candidate):
                    qwerty_candidates.add(candidate)
        if qwerty_candidates:
            qwerty_map[word] = sorted(qwerty_candidates)

        # 2. 1-edit transposition / deletion / insertion real words (length >= 4)
        edit_candidates = set()
        if len(word) >= 4:
            for index in range(len(word) - 1):
                swapped = word[:index] + word[index + 1] + word[index] + word[index + 2:]
                if swapped in frequent and not same_stem(word, swapped):
                    edit_candidates.add(swapped)
            for index in range(len(word)):
                deleted = word[:index] + word[index + 1:]
                if len(deleted) >= 3 and deleted in frequent and not same_stem(word, deleted):
                    edit_candidates.add(deleted)
            for index in range(len(word) + 1):
                for character in "etaoinshrdlcumwfgypbvkjxqz":
                    inserted = word[:index] + character + word[index:]
                    if inserted in frequent and not same_stem(word, inserted):
                        edit_candidates.add(inserted)
        edit_candidates -= qwerty_candidates
        if edit_candidates:
            edit1_map[word] = sorted(edit_candidates)

        # 3. Same-prefix phone-autocorrect real words (length >= 4)
        if len(word) >= 4:
            pool = by_prefix2.get(word[:2], ())
            prefix_candidates = []
            for candidate in pool:
                if candidate == word or candidate in qwerty_candidates or candidate in edit_candidates:
                    continue
                if abs(len(candidate) - len(word)) > 3 or same_stem(word, candidate):
                    continue
                if difflib.SequenceMatcher(None, word, candidate, autojunk=False).ratio() >= 0.48:
                    prefix_candidates.append(candidate)
            if prefix_candidates:
                # Prefer closer-length, higher-frequency phone autocorrect candidates.
                prefix_candidates.sort(key=lambda candidate: (-common_words[candidate], abs(len(candidate) - len(word))))
                prefix_map[word] = prefix_candidates[:12]

    return qwerty_map, edit1_map, prefix_map


def corrupt_sentence(sentence, qwerty_map, edit1_map, prefix_map, held_words):
    rng = random.Random(hashlib.sha1(sentence.encode()).digest())
    if rng.random() < CLEAN_SHARE:
        return {"source": "realword", "noisy": sentence, "clean": sentence, "errors": [], "edits": []}

    matches = list(TOKEN.finditer(sentence))
    if len(matches) < 5:
        return None
    words = [match.group() for match in matches]
    ends = [match.end() for match in matches]
    gaps = [sentence[start:match.start()] for start, match in zip([0] + ends, matches)] + [sentence[ends[-1]:]]

    eligible = []
    for index, word in enumerate(words):
        if "'" in word:
            continue
        # Only lowercase words or sentence-initial capitalized words (skip mid-sentence names).
        if not (word.islower() or (index == 0 and word.istitle())):
            continue
        lower = word.lower()
        if lower in held_words:
            continue
        if lower in qwerty_map or lower in edit1_map or lower in prefix_map:
            eligible.append(index)

    if not eligible:
        return None

    target_count = 2 if len(words) >= 12 and len(eligible) >= 2 and rng.random() < 0.25 else 1
    chosen = sorted(rng.sample(eligible, min(target_count, len(eligible))))
    errors = []
    for index in chosen:
        original = words[index]
        lower = original.lower()
        pools = []
        if lower in qwerty_map:
            pools.append(("qwerty", 0.45, qwerty_map[lower]))
        if lower in edit1_map:
            pools.append(("edit1", 0.25, edit1_map[lower]))
        if lower in prefix_map:
            pools.append(("prefix", 0.30, prefix_map[lower]))
        total = sum(weight for _, weight, _ in pools)
        roll = rng.random() * total
        selected = pools[-1][2]
        for _, weight, candidates in pools:
            roll -= weight
            if roll <= 0:
                selected = candidates
                break
        replacement = rng.choice(selected)
        if original[0].isupper():
            replacement = replacement[0].upper() + replacement[1:]
        words[index] = replacement
        errors.append([replacement, original])

    noisy = "".join(gap + word for gap, word in zip(gaps, words)) + gaps[-1]
    if noisy == sentence:
        return None
    return {"source": "realword", "noisy": noisy, "clean": sentence, "errors": errors, "edits": []}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("lexicon", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("inputs", type=pathlib.Path, nargs="+")
    parser.add_argument("--max-sentences", type=int, default=1_200_000)
    arguments = parser.parse_args()

    held_words, held_sentences = load_held_out()
    common_words = load_common_words(arguments.lexicon)
    qwerty_map, edit1_map, prefix_map = build_confusion_tables(common_words, held_words)
    print(f"tables built: {len(qwerty_map):,} qwerty, {len(edit1_map):,} edit1, {len(prefix_map):,} prefix words", flush=True)

    seen = set()
    written = clean_count = noisy_count = 0
    with open(arguments.output, "w") as out:
        for path in arguments.inputs:
            with open(path, encoding="utf-8", errors="replace") as source:
                for line in source:
                    if written >= arguments.max_sentences:
                        break
                    if not line.strip():
                        continue
                    row = json.loads(line)
                    clean = row.get("clean", "").strip()
                    if not clean or not clean.isascii() or len(clean) > 260:
                        continue
                    key = clean.lower()
                    if key in seen or key in held_sentences:
                        continue
                    seen.add(key)
                    pair = corrupt_sentence(clean, qwerty_map, edit1_map, prefix_map, held_words)
                    if pair is None:
                        continue
                    out.write(json.dumps(pair) + "\n")
                    written += 1
                    if pair["errors"]:
                        noisy_count += 1
                    else:
                        clean_count += 1
            if written >= arguments.max_sentences:
                break
    print(f"wrote {written:,} real-word pairs ({noisy_count:,} corrupted, {clean_count:,} clean)", flush=True)


if __name__ == "__main__":
    main()
