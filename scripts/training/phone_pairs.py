#!/usr/bin/env python3
"""Writes training pairs from sentences people really typed on their phones.

Usage: python3 scripts/training/phone_pairs.py DATA_DIRECTORY OUTPUT.jsonl

DATA_DIRECTORY/ite holds sentences.csv and test_sections_labeled.csv from
the ITE typing study (CC BY 4.0). Each pair is what one person submitted and
the sentence they were asked to type. Sentences held out for the frozen and
tuning sets are skipped. Attempts that reword the sentence or abandon it
are dropped: the words must line up one for one and at most a third of them
may differ. At most ATTEMPTS_PER_SENTENCE are kept for a sentence, a third
of them typed correctly, so no one sentence is seen too often.
"""
import collections
import csv
import difflib
import hashlib
import json
import pathlib
import re
import sys

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
ATTEMPTS_PER_SENTENCE = 150


def words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'"))


def main():
    data, output = pathlib.Path(sys.argv[1]), sys.argv[2]
    held = set((FROZEN / "held-out-sentences.txt").read_text().split("\n") + (FROZEN / "tuning-sentences.txt").read_text().split("\n") + (FROZEN / "fitting-sentences.txt").read_text().split("\n"))
    held_words = set((FROZEN / "held-out-words.txt").read_text().split("\n") + (FROZEN / "tuning-words.txt").read_text().split("\n") + (FROZEN / "fitting-words.txt").read_text().split("\n"))
    csv.field_size_limit(1 << 30)
    with open(data / "ite/sentences.csv", newline="") as file:
        targets = {row["SENTENCE_ID"]: row["SENTENCE"].strip() for row in csv.DictReader(file)}
    wrong, right = collections.defaultdict(dict), collections.defaultdict(set)
    with open(data / "ite/test_sections_labeled.csv", newline="") as file:
        for row in csv.DictReader(file):
            target, entered = targets.get(row["SENTENCE_ID"]), row["USER_INPUT"].strip()
            if target is None or target in held or not entered.isascii() or not target.isascii():
                continue
            wanted, written = words(target), words(entered)
            if written == wanted:
                right[target].add(entered)
                continue
            if len(written) != len(wanted) or len(wanted) < 4:
                continue
            errors = [[typed, meant] for typed, meant in zip(written, wanted) if typed != meant]
            if len(errors) * 3 > len(wanted) or any(meant in held_words for _, meant in errors):
                continue
            if all(difflib.SequenceMatcher(None, typed, meant, autojunk=False).ratio() >= 0.4 for typed, meant in errors):
                wrong[target][entered] = errors
    count = collections.Counter()
    with open(output, "w") as file:
        for target in sorted(set(wrong) | set(right)):
            rank = lambda text: hashlib.sha1(text.encode()).hexdigest()
            mistaken = sorted(wrong[target], key=rank)[:ATTEMPTS_PER_SENTENCE * 2 // 3]
            correct = sorted(right[target], key=rank)[:max(1, len(mistaken) // 2)]
            for entered in mistaken + correct:
                errors = wrong[target].get(entered, [])
                file.write(json.dumps({"source": "phone", "noisy": entered, "clean": target, "errors": errors, "edits": []}) + "\n")
                count["with mistakes" if errors else "typed correctly"] += 1
    print(len(set(wrong) | set(right)), "sentences;", dict(count))


if __name__ == "__main__":
    main()
