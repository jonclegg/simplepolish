#!/usr/bin/env python3
"""Keeps the teacher's corrections that look safe to learn from.

Usage: python3 teacher_filter.py INPUTS.json OUTPUTS.json KEPT.json

Drops an answer that changes a number, a name (beyond a close spelling) or how
many negative words there are, strays far from the text, or still has a filler word.
"""
import collections
import difflib
import json
import pathlib
import re
import sys

from edits import words

NEGATIVE = re.compile(r"\b(not|no|never|none|nothing|nobody|without|cannot|\w+n['’]?t|dont|cant|wont)\b", re.I)
FILLER = {"um", "uh", "er", "erm"}
FILLERS_SPOKEN = re.compile(r"\b(um|uh|er|erm|you know|i mean)\b")
COMMON = set("I I'm I've I'll I'd".split())


def names(text):
    """Capitalised words that don't open a sentence, and words with capitals inside."""
    return [word for before, word in re.findall(r"(?<!\S)(?=(\S+)\s+([A-Z][\w'-]+))", text) if before[-1] not in ".?!:" and word not in COMMON]


def with_typed_marks(text, output):
    """The answer with the plain quotes and dashes people type, unless the writer used the curly ones."""
    if not re.search("[‘’“”]", text):
        output = output.translate(str.maketrans({"‘": "'", "’": "'", "“": '"', "”": '"'}))
    return output if "—" in text else re.sub(r"\s*—\s*", " - ", output)


def problem(row, output):
    text = row["input"]
    if not output or "<text>" in output or "\n" in output and "\n" not in text:
        return "format"
    if collections.Counter(re.findall(r"\d+", text)) != collections.Counter(re.findall(r"\d+", output)):
        return "number"
    spoken = FILLERS_SPOKEN.sub("", text.lower()) if row["kind"] == "dictated" else text
    old, new = words(spoken), words(output)
    if set(new) & FILLER - (set() if row["kind"] == "dictated" else set(old)):
        return "filler"
    if not 0.75 <= len(new) / max(1, len(old)) <= 1.25:
        return "length"
    if difflib.SequenceMatcher(None, old, new, autojunk=False).ratio() < 0.55:
        return "far from the text"
    if len(NEGATIVE.findall(text)) != len(NEGATIVE.findall(output)):
        return "negative"
    said = {word.lower() for word in re.findall(r"[\w'-]+", output)}
    for name in names(text):
        if name.lower() not in said and not difflib.get_close_matches(name.lower(), said, n=1, cutoff=0.75):
            return "name"
    return None


def main():
    inputs, outputs = (json.loads(pathlib.Path(path).read_text(encoding="utf-8")) for path in sys.argv[1:3])
    kept, dropped = [], collections.Counter()
    for row, output in zip(inputs, outputs, strict=True):
        output = with_typed_marks(row["input"], output)
        reason = problem(row, output)
        if reason:
            dropped[reason] += 1
        else:
            kept.append({**row, "output": output})
    pathlib.Path(sys.argv[3]).write_text(json.dumps(kept, ensure_ascii=False), encoding="utf-8")
    print(f"kept {len(kept)} of {len(inputs)}", dict(collections.Counter(row["kind"] for row in kept)), "| dropped:", dict(dropped),
          f"| unchanged {sum(row['input'] == row['output'] for row in kept)}")


if __name__ == "__main__":
    main()
