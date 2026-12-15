#!/usr/bin/env python3
"""Builds the frozen spelling test set from published collections.

Usage: python3 scripts/frozen/build.py DATA_DIRECTORY [tuning|fitting]

With "tuning" or "fitting" it builds another set the same way, each from
its own fifth of the words and sentences: spelling-tuning.json with
tuning-words.txt and tuning-sentences.txt, or spelling-fitting.json with
fitting-words.txt and fitting-sentences.txt. The decision step is fitted on
the fitting set and its settings are chosen on the tuning set. The frozen
set is only ever scored, never tuned against. Training uses none of them.

DATA_DIRECTORY holds the downloads listed in scripts/frozen/README.md:
  wikipedia/for_machines.txt, toefl/Annotations.tsv,
  tatoeba/eng_sentences_CC0.tsv.bz2, ite/sentences.csv,
  ite/test_sections_labeled.csv

Every choice is made from a hash of the text, so the same downloads give the
same test set. A fifth of the intended words and a fifth of the phone typing
sentences are held out for testing. Training data must never use a word in
held-out-words.txt or a sentence in held-out-sentences.txt.
"""
import bz2
import csv
import hashlib
import json
import pathlib
import re
import sys

REPAIRS_PER_WORD = 2
PRESERVED = 500
TYPED_PER_SENTENCE = 4
HERE = pathlib.Path(__file__).parent
SET = sys.argv[2] if len(sys.argv) > 2 else "frozen"
FIFTH = {"frozen": 0, "tuning": 1, "fitting": 2}[SET]
FILES = ("spelling-frozen.json", "held-out-words.txt", "held-out-sentences.txt") if SET == "frozen" else \
    (f"spelling-{SET}.json", f"{SET}-words.txt", f"{SET}-sentences.txt")


def rank(text):
    return hashlib.sha1(text.encode()).hexdigest()


def held_out(word):
    return int(rank(word), 16) % 5 == FIFTH


def read_pairs(data):
    pairs = set()
    for line in (data / "wikipedia/for_machines.txt").read_text().splitlines():
        wrong, arrow, right = line.strip().partition("->")
        if arrow and "," not in right:
            pairs.add((wrong.strip(), right.strip(), "wikipedia"))
    with open(data / "toefl/Annotations.tsv", newline="") as file:
        for row in csv.DictReader(file, delimiter="\t"):
            if row["Type"] == "M":
                pairs.add((row["Misspelling"].lower(), row["Correction"].lower(), "toefl-spell"))
    plain = re.compile(r"[a-z]{3,}")
    return sorted(p for p in pairs if plain.fullmatch(p[0]) and plain.fullmatch(p[1]) and p[0] != p[1])


def read_sentences(data):
    shape = re.compile(r"[A-Z][A-Za-z' ,-]+[.?!]")
    sentences = []
    with bz2.open(data / "tatoeba/eng_sentences_CC0.tsv.bz2", "rt") as file:
        for line in file:
            text = line.split("\t")[2].strip()
            if shape.fullmatch(text) and 5 <= len(text.split()) <= 18:
                sentences.append(text)
    return sorted(set(sentences))


def words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("\u2019", "'"))


def distance(first, second):
    row = list(range(len(second) + 1))
    for i, a in enumerate(first, 1):
        previous, row[0] = row[0], i
        for j, b in enumerate(second, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (a != b))
    return row[-1]


def read_phone_typing(data):
    """Sentences as people submitted them on their own phones, with
    autocorrect on or off, next to the sentence they were asked to type.
    Keep attempts with one or two wrong words that resemble the target, and
    drop abandoned or reworded attempts."""
    csv.field_size_limit(1 << 30)
    with open(data / "ite/sentences.csv", newline="") as file:
        targets = {row["SENTENCE_ID"]: row["SENTENCE"].strip() for row in csv.DictReader(file)}
    held = {key: text for key, text in targets.items() if held_out(text)}
    typed, severe, correct = {}, {}, set()
    with open(data / "ite/test_sections_labeled.csv", newline="") as file:
        for row in csv.DictReader(file):
            target = held.get(row["SENTENCE_ID"])
            entered = row["USER_INPUT"].strip()
            if target is None or not entered.isascii() or not target.isascii():
                continue
            wanted, written = words(target), words(entered)
            if written == wanted:
                correct.add(target)
                continue
            if len(written) != len(wanted) or len(wanted) < 4:
                continue
            errors = [(w, t) for w, t in zip(written, wanted) if w != t]
            if len(errors) <= 2 and all(distance(w, t) <= max(1, len(t) // 3) for w, t in errors):
                typed.setdefault(target, {})[entered] = errors
            # One long word typed badly wrong, but still more right than not.
            elif len(errors) == 1 and len(errors[0][1]) >= 6 and \
                    len(errors[0][1]) // 3 < distance(*errors[0]) <= len(errors[0][1]) * 0.6:
                severe.setdefault(target, {})[entered] = errors
    cases = []
    for target, attempts in sorted(typed.items()):
        for entered in sorted(attempts, key=rank)[:TYPED_PER_SENTENCE]:
            cases.append({"group": "phone-typing", "errors": attempts[entered], "input": entered, "expected": target})
    cases += [{"group": "phone-unchanged", "input": t, "expected": t} for t in sorted(correct)]
    for target, attempts in sorted(severe.items()):
        for entered in sorted(attempts, key=rank)[:TYPED_PER_SENTENCE]:
            cases.append({"group": "phone-severe", "errors": attempts[entered], "input": entered, "expected": target})
    return cases, sorted(held.values())


def main():
    data = pathlib.Path(sys.argv[1])
    pairs = read_pairs(data)
    sentences = read_sentences(data)
    earlier = ["frozen", "tuning", "fitting"][:FIFTH]  # no sentence of an earlier set is reused
    used_before = {case["expected"] for name in earlier for case in json.loads((HERE / f"spelling-{name}.json").read_text())}
    sentences = [sentence for sentence in sentences if sentence not in used_before]
    containing = {}
    for sentence in sentences:
        for word in set(re.findall(r"\b[a-z]{3,}\b", sentence)):
            containing.setdefault(word, []).append(sentence)

    cases, used = [], set()
    by_word = {}
    for wrong, right, source in pairs:
        if held_out(right) and right in containing:
            by_word.setdefault(right, []).append((wrong, source))
    for right, misspellings in sorted(by_word.items()):
        chosen = sorted(misspellings, key=lambda m: rank(m[0]))[:REPAIRS_PER_WORD]
        for wrong, source in chosen:
            sentence = min(containing[right], key=lambda s: rank(wrong + s))
            used.add(sentence)
            cases.append({
                "group": source, "errors": [[wrong, right]],
                "input": re.sub(rf"\b{right}\b", wrong, sentence, count=1), "expected": sentence,
            })
    unchanged = sorted((s for s in sentences if s not in used), key=rank)[:PRESERVED]
    cases += [{"group": "unchanged", "input": s, "expected": s} for s in unchanged]
    phone, held_sentences = read_phone_typing(data)
    cases += phone
    (HERE / FILES[2]).write_text("\n".join(held_sentences) + "\n")

    lines = ",\n".join("  " + json.dumps(case, separators=(",", ":")) for case in cases)
    (HERE / FILES[0]).write_text("[\n" + lines + "\n]\n")
    held_words = sorted({right for _, right, _ in pairs if held_out(right)})
    (HERE / FILES[1]).write_text("\n".join(held_words) + "\n")
    print(f"{len(pairs)} pairs, {len(sentences)} sentences, {len(by_word)} held-out words with a sentence")
    for group in sorted({case["group"] for case in cases}):
        print(f"{group}: {sum(case['group'] == group for case in cases)}")
    print(f"{len(held_words)} held-out words, {len(held_sentences)} held-out phone sentences")


if __name__ == "__main__":
    main()
