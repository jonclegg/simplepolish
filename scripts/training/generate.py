#!/usr/bin/env python3
"""Writes training pairs: a clean sentence and the same sentence with typing
mistakes put in.

Usage: python3 scripts/training/generate.py DATA_DIRECTORY TABLES_DIRECTORY OUTPUT.jsonl [COPIES]

DATA_DIRECTORY holds tatoeba-full/eng_sentences.tsv.bz2 (CC BY 2.0 FR).
TABLES_DIRECTORY holds the output of typo_tables.py. Each line of the output
is {"noisy", "clean", "errors": [[typed, intended], ...]}.

Four kinds of mistake:
  real         a mistake someone made on this exact word, from typos.tsv
  slips        one to five slips of the kinds and rates in typing-statistics.json
  disaster     a longer word typed mostly wrong: three to six slips at once
  autocorrect  a different real word that starts the same way, as a phone
               substitutes for a badly typed one ("accords" for "across")
The shares are set so that check.py's comparison with real phone mistakes,
which the generator never sees, comes out close.
About three sentences in ten are left clean. Words and sentences held out
for the frozen test set are never used. The same inputs give the same file.
"""
import bz2
import collections
import difflib
import hashlib
import json
import pathlib
import random
import re
import sys

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
CLEAN_SHARE = 0.30
MISTAKES_PER_SENTENCE = [(1, 0.62), (2, 0.26), (3, 0.12)]
REAL_SHARE = 0.45
DISASTER_SHARE = 0.20
AUTOCORRECT_SHARE = 0.10
REAL_WORD_WEIGHT = 4
COMMON = 20  # times a word must appear in lower case to count as an ordinary word
SOUNDS = [("ph", "f"), ("tion", "shun"), ("ough", "uf"), ("ei", "ie"), ("ie", "ei"), ("c", "k"), ("c", "s"),
          ("ea", "ee"), ("au", "o"), ("y", "i"), ("ps", "s"), ("ch", "k"), ("qu", "kw"), ("ou", "u"), ("ee", "ea")]


def neighbours_of(key):
    for row, keys in enumerate(ROWS):
        if key in keys:
            column = keys.index(key)
            near = [keys[c] for c in (column - 1, column + 1) if 0 <= c < len(keys)]
            for other in (row - 1, row + 1):
                if 0 <= other < len(ROWS):
                    near += [ROWS[other][c] for c in (column - 1, column, column + 1) if 0 <= c < len(ROWS[other])]
            return near
    return []


def pick(rng, weighted):
    total = sum(weight for _, weight in weighted)
    point = rng.random() * total
    for value, weight in weighted:
        point -= weight
        if point <= 0:
            return value
    return weighted[-1][0]


def slip(rng, word, kind):
    letters = [i for i, c in enumerate(word) if c.isalpha()]
    if not letters:
        return word
    at = rng.choice(letters)
    if kind == "neighbour":
        near = neighbours_of(word[at])
        return word[:at] + rng.choice(near) + word[at + 1:] if near else word
    if kind == "drop":
        return word[:at] + word[at + 1:] if len(word) > 2 else word
    if kind == "double":
        return word[:at] + word[at] + word[at:]
    if kind == "extra":
        near = neighbours_of(word[at]) or list("aeiou")
        return word[:at] + rng.choice(near) + word[at:]
    if kind == "swap":
        return word[:at] + word[at + 1:at + 2] + word[at] + word[at + 2:] if at + 1 < len(word) else word
    return word[:at] + rng.choice("abcdefghijklmnopqrstuvwxyz") + word[at + 1:]


def disaster(rng, word, kinds):
    """A long word spelled by ear and typed carelessly."""
    typed = word
    for meant, heard in rng.sample(SOUNDS, len(SOUNDS)):
        if meant in typed and rng.random() < 0.6:
            typed = typed.replace(meant, heard, 1)
            break
    for _ in range(rng.randint(3, 6)):
        typed = slip(rng, typed, pick(rng, kinds))
    return typed


def main():
    data, tables, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
    copies = int(sys.argv[4]) if len(sys.argv) > 4 else 2
    held_words = set((FROZEN / "held-out-words.txt").read_text().split("\n"))
    frozen = {case["expected"] for case in json.loads((FROZEN / "spelling-frozen.json").read_text())}
    frozen |= set((FROZEN / "held-out-sentences.txt").read_text().split("\n"))

    real = collections.defaultdict(lambda: collections.Counter())
    for line in (tables / "typos.tsv").read_text().splitlines():
        right, wrong, count, source = line.split("\t")
        # Flatten the counts so "im" doesn't crowd out everything else.
        real[right][wrong] += int(count) ** 0.5
    statistics = json.loads((tables / "typing-statistics.json").read_text())
    phone = statistics["phone-before-autocorrect"]
    slip_counts = [(int(n), share) for n, share in phone["slips_per_word"].items()]
    kinds = list(phone["kinds"].items()) + [("swap", 0.04)]

    shape = re.compile(r"[A-Z][A-Za-z' ,.?!-]+")
    token = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
    written = collections.Counter()
    sentences, ordinary = [], collections.Counter()
    with bz2.open(data / "tatoeba-full/eng_sentences.tsv.bz2", "rt") as source:
        for line in source:
            clean = line.rstrip("\n").split("\t")[2].strip()
            if clean in frozen or not shape.fullmatch(clean) or not 3 <= len(clean.split()) <= 30:
                continue
            sentences.append(clean)
            ordinary.update(re.findall(r"\b[a-z]+(?:'[a-z]+)?\b", clean))
    sentences = sorted(set(sentences))
    # After autocorrect, a quarter of what is still wrong is a real word
    # ("cab" for "can"). Those are the hardest to notice, so favour them.
    real = {right: [(wrong, weight * (REAL_WORD_WEIGHT if ordinary[wrong] >= COMMON else 1))
                    for wrong, weight in wrongs.items()] for right, wrongs in real.items()}
    similar = collections.defaultdict(list)
    for word, count in sorted(ordinary.items()):
        if count >= COMMON and len(word) >= 4 and word.isalpha():
            similar[word[:2]].append(word)
    with open(output, "w") as target:
        for clean in sentences:
            for copy in range(copies):
                rng = random.Random(hashlib.sha1(f"{copy}:{clean}".encode()).digest())
                errors, noisy = [], clean
                if rng.random() >= CLEAN_SHARE:
                    # Names and rare words are left alone: nobody can know how
                    # a stranger's name is spelled, and the model shouldn't guess.
                    spans = [m for m in token.finditer(clean)
                             if m.group().lower() not in held_words and len(m.group()) >= 2
                             and ordinary[m.group().lower()] >= COMMON and (m.start() == 0 or m.group()[0].islower())]
                    chosen = rng.sample(spans, min(len(spans), pick(rng, MISTAKES_PER_SENTENCE)))
                    for match in sorted(chosen, key=lambda m: -m.start()):
                        word = match.group()
                        lower = word.lower()
                        roll = rng.random()
                        if lower in real and roll < REAL_SHARE:
                            typed, kind = pick(rng, real[lower]), "real"
                        elif len(lower) >= 5 and roll > 1 - DISASTER_SHARE:
                            typed, kind = disaster(rng, lower, kinds), "disaster"
                        elif len(lower) >= 4 and roll > 1 - DISASTER_SHARE - AUTOCORRECT_SHARE and similar.get(lower[:2]):
                            near = [w for w in rng.sample(similar[lower[:2]], min(40, len(similar[lower[:2]])))
                                    if w != lower and abs(len(w) - len(lower)) <= 3
                                    and difflib.SequenceMatcher(None, w, lower).ratio() >= 0.5]
                            typed, kind = (near[0], "autocorrect") if near else (lower, "slips")
                        else:
                            typed, kind = lower, "slips"
                            for _ in range(pick(rng, slip_counts)):
                                typed = slip(rng, typed, pick(rng, kinds))
                        if typed == lower or not typed:
                            continue
                        if word[0].isupper() and rng.random() < 0.8:
                            typed = typed[0].upper() + typed[1:]
                        noisy = noisy[:match.start()] + typed + noisy[match.end():]
                        errors.append([typed, word])
                        written[kind] += 1
                written["clean" if not errors else "with mistakes"] += 1
                target.write(json.dumps({"noisy": noisy, "clean": clean, "errors": errors[::-1]}) + "\n")
    print(dict(written))


if __name__ == "__main__":
    main()
