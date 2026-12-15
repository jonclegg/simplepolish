#!/usr/bin/env python3
"""Compares the generated mistakes with real ones the generator never saw:
the phone typing sentences in the frozen test set.

Usage: python3 scripts/training/check.py PAIRS.jsonl [READ_EVERY_NTH_PAIR]
"""
import collections
import itertools
import json
import pathlib
import random
import sys

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from typo_tables import slips  # noqa: E402

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"


def profile(errors, ordinary):
    number, kinds, real_words = collections.Counter(), collections.Counter(), 0
    for wrong, right in errors:
        found = slips(wrong.lower(), right.lower())
        number["3 or more" if len(found) >= 3 else str(len(found))] += 1
        kinds.update(found)
        real_words += wrong.lower() in ordinary
    total, all_kinds = len(errors), sum(kinds.values())
    row = {f"{n} slips": number[n] / total for n in ("1", "2", "3 or more")}
    row.update({kind: kinds[kind] / all_kinds for kind in ("neighbour", "drop", "extra", "double", "swap", "other")})
    row["typed word is a real word"] = real_words / total
    return row


def main():
    step = int(sys.argv[2]) if len(sys.argv) > 2 else 25
    with open(sys.argv[1]) as file:
        pairs = [json.loads(line) for line in itertools.islice(file, 0, None, step)]
    ordinary = collections.Counter(w for p in pairs for w in p["clean"].lower().split())
    ordinary = {w for w, n in ordinary.items() if n >= 5}
    generated = [e for p in pairs for e in p["errors"]]
    cases = json.loads((FROZEN / "spelling-frozen.json").read_text())
    real = [e for c in cases if c["group"].startswith("phone-") for e in c.get("errors", [])]
    ours, theirs = profile(generated, ordinary), profile(real, ordinary)
    print(f"{'':28}{'generated':>10}{'real phone':>12}")
    for key in ours:
        print(f"{key:28}{100 * ours[key]:9.1f}%{100 * theirs[key]:11.1f}%")
    clean = sum(p["noisy"] == p["clean"] for p in pairs) / len(pairs)
    print(f"texts left clean: {100 * clean:.1f}% of {len(pairs)}")
    rng = random.Random(7)
    for pair in rng.sample([p for p in pairs if p["noisy"] != p["clean"]], 30):
        print(pair["noisy"], "|", pair["errors"], pair["edits"])


if __name__ == "__main__":
    main()
