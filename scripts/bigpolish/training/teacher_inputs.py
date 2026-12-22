#!/usr/bin/env python3
"""Picks the messy texts the teacher model corrects, leaving out every test text.

Usage: python3 teacher_inputs.py EDITS_DIRECTORY DATA_DIRECTORY CASES_DIRECTORY OUTPUT.json

Every reworded post from edits.py is used, topped up with other edited posts.
A share is made to look dictated, with fillers, repeated words and no
punctuation, so the teacher also shows how to clean those up.
"""
import json
import pathlib
import random
import re
import sys

from build_tests import reworded
from prepare import by_opening, contains_held_out, held_out

OTHER_EDITS = 9000
DICTATED = 3000
FILLERS = ["um", "um", "uh", "uh", "er", "erm", "you know", "I mean"]


def dictate(generator, text):
    """The text as a phone might write down someone saying it."""
    words = re.sub(r"[.,?!;:\"()]", "", text).lower().split()
    result = []
    for word in words:
        if generator.random() < 0.08:
            result.append(generator.choice(FILLERS))
        result.append(word)
        if generator.random() < 0.04:
            result.append(word)
    return " ".join([generator.choice(["um", "so", "okay so", "uh"]), *result])


def main():
    edits, data, cases, output = map(pathlib.Path, sys.argv[1:5])
    generator = random.Random(20261222)
    held = held_out(cases, data)
    openings = by_opening(held)
    seen, awkward, other = set(), [], []
    with open(edits / "edits.jsonl", encoding="utf-8") as file:
        for pair in map(json.loads, file):
            if pair["noisy"] in seen or contains_held_out(pair["noisy"], held, openings) or contains_held_out(pair["clean"], held, openings):
                continue
            seen.add(pair["noisy"])
            (awkward if reworded(pair) else other).append(pair)
    generator.shuffle(other)
    dictated = [pair for pair in other[OTHER_EDITS:] if len(pair["clean"].split()) <= 45][:DICTATED]
    chosen = ([{"kind": "awkward", "input": pair["noisy"], "human": pair["clean"]} for pair in awkward]
              + [{"kind": "edited", "input": pair["noisy"], "human": pair["clean"]} for pair in other[:OTHER_EDITS]]
              + [{"kind": "dictated", "input": dictate(generator, pair["clean"]), "human": pair["clean"]} for pair in dictated])
    generator.shuffle(chosen)
    output.write_text(json.dumps(chosen, ensure_ascii=False), encoding="utf-8")
    print({kind: sum(row["kind"] == kind for row in chosen) for kind in ("awkward", "edited", "dictated")},
          f"{sum(len(row['input']) for row in chosen) / 1e6:.1f}M characters")


if __name__ == "__main__":
    main()
