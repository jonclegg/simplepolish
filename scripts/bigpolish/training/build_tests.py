#!/usr/bin/env python3
"""Builds the tests of rewording, protected text, dictation and requests.

Usage: python3 build_tests.py EDITS_DIRECTORY OUTPUT_DIRECTORY

Lines of protected.txt and dictation.txt in tests/ alternate between tuning and
final; every line of requests.txt is final. The awkward texts are
from edits.py's tuning and final posts, where an editor changed the wording and
not only spelling. Writes OUTPUT_DIRECTORY/{tuning,final}/*.json.
"""
import difflib
import json
import pathlib
import random
import sys

from edits import words

TESTS = pathlib.Path(__file__).parent / "tests"
AWKWARD = {"tuning": 150, "final": 250}


def reworded(pair):
    old, new = words(pair["noisy"]), words(pair["clean"])
    replaced = [(old[a:b], new[c:d]) for kind, a, b, c, d in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes() if kind != "equal"]
    # A close spelling is a typo; anything else is wording.
    return 10 <= len(old) <= 70 and sum(
        max(len(before), len(after)) for before, after in replaced
        if difflib.SequenceMatcher(None, " ".join(before), " ".join(after)).ratio() < 0.7) >= 4


def main():
    edits, output = map(pathlib.Path, sys.argv[1:3])
    lines = {name: [line.split(" || ") for line in (TESTS / f"{name}.txt").read_text(encoding="utf-8").splitlines()] for name in ("protected", "dictation")}
    for part, place in (("tuning", 0), ("final", 1)):
        (output / part).mkdir(parents=True, exist_ok=True)
        with open(edits / f"{part}-edits.jsonl", encoding="utf-8") as file:
            pairs = [pair for pair in map(json.loads, file) if reworded(pair)]
        picked = random.Random(7).sample(pairs, AWKWARD[part])
        cases = {
            "awkward": [{"group": "awkward", "input": pair["noisy"], "references": [pair["clean"]]} for pair in picked],
            "protected": [{"group": "protected", "input": text, "keep": keep.split(" ; ")} for text, keep in lines["protected"][place::2]],
            "dictation": [{"group": "dictation", "input": text, "fillers": fillers.split(), "content": content.split()}
                          for text, fillers, content in lines["dictation"][place::2]],
        }
        if part == "final":
            cases["requests"] = [{"group": "requests", "input": line} for line in (TESTS / "requests.txt").read_text(encoding="utf-8").splitlines()]
        for name, chosen in cases.items():
            (output / part / f"{name}.json").write_text(json.dumps(chosen, ensure_ascii=False, indent=1), encoding="utf-8")
        print(part, {name: len(chosen) for name, chosen in cases.items()}, "of", len(pairs), "reworded")


if __name__ == "__main__":
    main()
