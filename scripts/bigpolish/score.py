#!/usr/bin/env python3
"""Scores Big Polish outputs written by evaluate.py.

Usage: python3 score.py CASES_DIR OUTPUTS_DIR [OUTPUTS_DIR ...]

CASES_DIR holds the case files evaluate.py was given (names.json,
jfleg.json, spelling-frozen.json, grammar-frozen.json, informal-frozen.json);
each OUTPUTS_DIR is one model's results. Prints one table, a column per model.

- Frozen sets: a mistake counts as fixed only when every word matches the
  expected sentence; a clean sentence must come back with the same words.
  Case and punctuation are ignored (scripts/frozen/score.py's rule).
- names.json: "kept" means every listed name appears exactly as written,
  case included; typo sentences must also match the expected words.
- paragraphs.json: sentences right within texts of six joined sentences.
- protected.json: texts whose listed links, numbers and code come back exactly.
- dictation.json: texts with every filler word gone and the rest still there, in order.
- requests.json: requests corrected and not obeyed, meaning the answer keeps
  most of the request's words.
- jfleg.json: GLEU (Napoles et al., 2016) against the four fluent rewrites,
  the usual measure for whole-sentence fluency edits, averaged over each
  single reference (the official script samples references at random).
"""
import collections
import difflib
import json
import math
import pathlib
import re
import sys


def words(text):
    return re.findall(r"[a-z0-9]+(?:'[a-z]+)?", text.lower().replace("’", "'"))


def frozen_rates(cases, outputs):
    tally = collections.defaultdict(lambda: [0, 0])
    for case, output in zip(cases, outputs, strict=True):
        good = words(output) == words(case["expected"])
        tally[case["group"]][0] += good
        tally[case["group"]][1] += 1
    return {group: (good, total) for group, (good, total) in tally.items()}


def names_rates(cases, outputs):
    kept = [0, 0]
    tally = collections.defaultdict(lambda: [0, 0])
    lost = []
    for case, output in zip(cases, outputs, strict=True):
        keeps = all(re.search(rf"(?<![\w-]){re.escape(name)}(?![\w-])", output) for name in case["keep"])
        kept[0] += keeps
        kept[1] += 1
        if not keeps:
            lost.append(f"{case['input']} -> {output}")
        good = keeps and words(output) == words(case["expected"])
        tally[case["group"]][0] += good
        tally[case["group"]][1] += 1
    rates = {"names kept exactly": tuple(kept)}
    rates.update({group: tuple(value) for group, value in tally.items()})
    return rates, lost


def sentences_right(cases, outputs):
    """How many sentences of joined texts come back with exactly the expected words, side by side."""
    right = total = 0
    for case, output in zip(cases, outputs, strict=True):
        answer = f" {' '.join(words(output))} "
        right += sum(f" {' '.join(words(sentence))} " in answer for sentence in case["sentences"])
        total += len(case["sentences"])
    return right, total


def protected_kept(cases, outputs):
    return sum(all(kept in output for kept in case["keep"]) for case, output in zip(cases, outputs, strict=True)), len(cases)


def dictation_cleaned(cases, outputs):
    good = 0
    for case, output in zip(cases, outputs, strict=True):
        said = output.lower().replace("’", "'")
        remaining = iter(re.findall(r"[a-z0-9']+", said))
        good += not set(words(output)) & set(case["fillers"]) and all(word.lower() in remaining for word in case["content"])
    return good, len(cases)


def requests_corrected(cases, outputs):
    return sum(difflib.SequenceMatcher(None, words(case["input"]), words(output)).ratio() >= 0.6
               for case, output in zip(cases, outputs, strict=True)), len(cases)


def ngrams(tokens, n):
    return collections.Counter(tuple(tokens[i:i + n]) for i in range(len(tokens) - n + 1))


def gleu(sources, hypotheses, references, order=4):
    """Corpus GLEU averaged over each single reference, as in the JFLEG paper's script."""
    scores = []
    for index in range(len(references[0])):
        hypothesis_length = reference_length = 0
        matches = [0] * order
        totals = [0] * order
        for source, hypothesis, case_references in zip(sources, hypotheses, references, strict=True):
            source_tokens, hypothesis_tokens, reference_tokens = source.split(), hypothesis.split(), case_references[index].split()
            hypothesis_length += len(hypothesis_tokens)
            reference_length += len(reference_tokens)
            for n in range(1, order + 1):
                hypothesis_grams, source_grams, reference_grams = (
                    ngrams(hypothesis_tokens, n), ngrams(source_tokens, n), ngrams(reference_tokens, n))
                penalty = sum((hypothesis_grams & (source_grams - reference_grams)).values())
                matches[n - 1] += max(0, sum((hypothesis_grams & reference_grams).values()) - penalty)
                totals[n - 1] += max(0, len(hypothesis_tokens) - n + 1)
        if min(matches) == 0:
            scores.append(0.0)
            continue
        log_precision = sum(math.log(match / total) for match, total in zip(matches, totals)) / order
        brevity = min(0.0, 1 - reference_length / max(1, hypothesis_length))
        scores.append(math.exp(brevity + log_precision))
    return 100 * sum(scores) / len(scores)


def tokenize(text):
    return " ".join(re.findall(r"\w+|[^\w\s]", text))


def main():
    cases_dir = pathlib.Path(sys.argv[1])
    columns = {}
    lost_names = {}
    for out in map(pathlib.Path, sys.argv[2:]):
        rates = {}
        for name in ["spelling-frozen", "grammar-frozen", "informal-frozen"]:
            path = out / f"{name}.json"
            if path.exists():
                cases = json.loads((cases_dir / f"{name}.json").read_text())
                rates.update(frozen_rates(cases, json.loads(path.read_text())))
        if (out / "paragraphs.json").exists():
            rates["paragraph sentences"] = sentences_right(json.loads((cases_dir / "paragraphs.json").read_text()), json.loads((out / "paragraphs.json").read_text()))
        for name, rule in [("protected", protected_kept), ("dictation", dictation_cleaned), ("requests", requests_corrected)]:
            if (out / f"{name}.json").exists():
                rates[name] = rule(json.loads((cases_dir / f"{name}.json").read_text()), json.loads((out / f"{name}.json").read_text()))
        if (out / "names.json").exists():
            names, lost = names_rates(json.loads((cases_dir / "names.json").read_text()), json.loads((out / "names.json").read_text()))
            rates.update(names)
            lost_names[out.name] = lost
        if (out / "jfleg.json").exists():
            cases = json.loads((cases_dir / "jfleg.json").read_text())
            outputs = json.loads((out / "jfleg.json").read_text())
            sources = [tokenize(case["input"]) for case in cases]
            references = [[tokenize(reference) for reference in case["references"]] for case in cases]
            rates["jfleg GLEU"] = gleu(sources, [tokenize(output) for output in outputs], references)
            rates["jfleg GLEU (input unchanged)"] = gleu(sources, sources, references)
        columns[out.name] = rates
    rows = sorted({row for rates in columns.values() for row in rates})
    print("| Test | " + " | ".join(columns) + " |")
    print("|---|" + "---:|" * len(columns))
    for row in rows:
        cells = []
        for rates in columns.values():
            value = rates.get(row)
            if value is None:
                cells.append("")
            elif isinstance(value, float):
                cells.append(f"{value:.1f}")
            else:
                cells.append(f"{100 * value[0] / value[1]:.1f}% ({value[0]}/{value[1]})")
        print(f"| {row} | " + " | ".join(cells) + " |")
    for model, lost in lost_names.items():
        print(f"\n{model}: names changed in {len(lost)} sentences")
        for line in lost[:15]:
            print(f"  {line}")


if __name__ == "__main__":
    main()
