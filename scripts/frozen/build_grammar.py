#!/usr/bin/env python3
"""Builds the grammar test sets from learners' real mistakes.

Usage: python3 scripts/frozen/build_grammar.py DATA_DIRECTORY

DATA_DIRECTORY holds the two archives of the BEA-2019 shared task, unpacked:
`fce/fce/m2/` and `wi/wi+locness/m2/`. It writes grammar-tuning.json,
grammar-fitting.json, grammar-frozen.json and grammar-pairs.jsonl into
DATA_DIRECTORY. Their licences don't allow passing the sentences on, so
none of these files is committed.

Every test sentence has one mistake. A learner's sentence is taken with all
of its teacher's corrections made except one, so the only thing wrong with
it is that one mistake, and the answer is the fully corrected sentence.
Every choice is made from a hash of the text, so the same downloads give
the same files.
"""
import collections
import hashlib
import json
import pathlib
import re
import sys

# The teacher's label for a correction (ERRANT's types) and the group it is scored in.
GROUPS = {
    "R:VERB:SVA": "agreement",
    "R:VERB:FORM": "verb-form", "R:VERB:INFL": "verb-form", "M:VERB:FORM": "verb-form", "U:VERB:FORM": "verb-form",
    "R:NOUN:NUM": "noun-number", "R:NOUN:INFL": "noun-number",
    "R:VERB:TENSE": "verb-tense",
    "M:DET": "article", "U:DET": "article", "R:DET": "article",
    "R:PREP": "preposition", "M:PREP": "preposition", "U:PREP": "preposition",
    "R:MORPH": "word-form", "R:ADJ:FORM": "word-form", "R:PRON": "word-form", "R:CONTR": "word-form",
    "R:NOUN:POSS": "word-form", "M:NOUN:POSS": "word-form",
}
MOST_IN_A_GROUP = 400
UNCHANGED = 600


def order(text):
    return hashlib.sha256(text.encode()).hexdigest()


def join_words(tokens):
    """The sentence as a person would type it, from the corpus's separated words."""
    text = " ".join(tokens)
    text = re.sub(r"\s+([.,!?;:%)\]])", r"\1", text)
    text = re.sub(r"([(\[£$])\s+", r"\1", text)
    text = re.sub(r"\s+(n't|'s|'m|'re|'ve|'ll|'d)\b", r"\1", text, flags=re.IGNORECASE)
    text = re.sub(r"\bcan not\b", "cannot", text)
    return text.strip()


def sentences(path):
    """Each sentence's words and its first teacher's corrections: (start, end, type, replacement words)."""
    for block in path.read_text().strip().split("\n\n"):
        lines = block.split("\n")
        tokens = lines[0][2:].split()
        edits = []
        for line in lines[1:]:
            span, kind, replacement, _, _, annotator = line[2:].split("|||")
            if annotator != "0" or kind == "noop":
                continue
            start, end = map(int, span.split())
            edits.append((start, end, kind, [] if replacement == "-NONE-" else replacement.split()))
        yield tokens, sorted(edits)


def corrected(tokens, edits, skip=None):
    result, at = [], 0
    for number, (start, end, _, replacement) in enumerate(edits):
        result += tokens[at:start] + (tokens[start:end] if number == skip else replacement)
        at = end
    return result + tokens[at:]


def usable(tokens, edits):
    if not 5 <= len(tokens) <= 35 or not tokens[0][:1].isupper() or tokens[-1] not in (".", "?", "!"):
        return False
    if any(kind == "UNK" for _, _, kind, _ in edits):
        return False
    # Shouted text and spaced-out hyphens ("end - of - term") aren't how the keyboard is used.
    if "-" in tokens or sum(token.isupper() and len(token) > 1 for token in tokens) > 2:
        return False
    if any(edits[number][1] > edits[number + 1][0] for number in range(len(edits) - 1)):
        return False
    return not any(mark in token for token in tokens for mark in "\"'`“”‘’<>/\\") or all(
        token in ("n't", "'s", "'m", "'re", "'ve", "'ll", "'d") or not re.search(r"[\"'`“”‘’<>/\\]", token) for token in tokens)


def cases(paths):
    grammar, unchanged, pairs = collections.defaultdict(list), [], []
    for path in paths:
        for tokens, edits in sentences(path):
            if not usable(tokens, edits):
                continue
            right = join_words(corrected(tokens, edits))
            pairs.append({"noisy": join_words(tokens), "clean": right})
            unchanged.append({"group": "grammar-unchanged", "input": right, "expected": right})
            for number, (start, end, kind, replacement) in enumerate(edits):
                group = GROUPS.get(kind)
                wrong, meant = " ".join(tokens[start:end]), " ".join(replacement)
                if not group or end - start > 2 or len(replacement) > 2 or wrong.lower() == meant.lower():
                    continue
                # The label also covers "our", "some" and "this"; only a, an and the are scored as articles.
                if group == "article" and not {wrong.lower(), meant.lower()} <= {"", "a", "an", "the"}:
                    continue
                typed = join_words(corrected(tokens, edits, skip=number))
                if typed != right:
                    grammar[group].append({"group": group, "kind": kind, "errors": [[wrong, meant]], "input": typed, "expected": right})
    chosen = []
    for group in sorted(grammar):
        distinct = {case["input"]: case for case in grammar[group]}
        chosen += sorted(distinct.values(), key=lambda case: order(case["input"]))[:MOST_IN_A_GROUP]
    distinct = {case["input"]: case for case in unchanged}
    chosen += sorted(distinct.values(), key=lambda case: order(case["input"]))[:UNCHANGED]
    return chosen, pairs


def main():
    data = pathlib.Path(sys.argv[1])
    fce, wi = data / "fce/fce/m2", data / "wi/wi+locness/m2"
    sets = {
        "tuning": [fce / "fce.dev.gold.bea19.m2", fce / "fce.test.gold.bea19.m2"],
        "frozen": [wi / "ABCN.dev.gold.bea19.m2"],
        "fitting": [fce / "fce.train.gold.bea19.m2"],
    }
    for name, paths in sets.items():
        chosen, _ = cases(paths)
        (data / f"grammar-{name}.json").write_text(json.dumps(chosen, indent=1, ensure_ascii=False))
        print(name, len(chosen), dict(collections.Counter(case["group"] for case in chosen)))
    # Whole sentences with all their mistakes, for training. Sentences in any
    # evaluation split (fitting, tuning, frozen) and held-out spelling words are left out.
    excluded = set()
    for name in sets:
        excluded.update(case["expected"].strip().lower() for case in json.loads((data / f"grammar-{name}.json").read_text()))
    frozen_dir = pathlib.Path(__file__).parent
    held_words = set()
    for split in ("held-out", "tuning", "fitting"):
        words_file = frozen_dir / f"{split}-words.txt"
        if words_file.exists():
            held_words.update(line.strip().lower() for line in words_file.read_text().splitlines() if line.strip())
    _, pairs = cases([fce / "fce.train.gold.bea19.m2", wi / "ABC.train.gold.bea19.m2"])
    filtered_pairs = []
    for pair in pairs:
        if pair["clean"].strip().lower() in excluded:
            continue
        changed_targets = set(re.findall(r"[a-z]+", pair["clean"].lower())) - set(re.findall(r"[a-z]+", pair["noisy"].lower()))
        if changed_targets & held_words:
            continue
        filtered_pairs.append(pair)
    with open(data / "grammar-pairs.jsonl", "w") as file:
        for pair in filtered_pairs:
            file.write(json.dumps(pair, ensure_ascii=False) + "\n")
    print("pairs", len(filtered_pairs), "with a mistake", sum(pair["noisy"] != pair["clean"] for pair in filtered_pairs))


if __name__ == "__main__":
    main()
