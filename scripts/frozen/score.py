#!/usr/bin/env python3
"""Scores the keyboard's outputs on the frozen spelling test set.

Usage: python3 scripts/frozen/score.py OUTPUTS.json [--show N] [--cases CASES.json]

OUTPUTS.json is the list written by scripts/run-english.swift for
scripts/frozen/spelling-frozen.json, or for the CASES.json named, which may
be a grammar set from build_grammar.py. Words are compared without case or
punctuation, so an added comma or period isn't counted as a change.
"""
import collections
import json
import pathlib
import re
import sys


def words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'"))


def main():
    named = sys.argv[sys.argv.index("--cases") + 1] if "--cases" in sys.argv else pathlib.Path(__file__).parent / "spelling-frozen.json"
    cases = json.loads(pathlib.Path(named).read_text())
    outputs = json.loads(pathlib.Path(sys.argv[1]).read_text())
    assert len(cases) == len(outputs)
    show = int(sys.argv[sys.argv.index("--show") + 1]) if "--show" in sys.argv else 0
    tally = collections.defaultdict(collections.Counter)
    examples = collections.defaultdict(list)
    for case, output in zip(cases, outputs):
        written, wanted = words(output), words(case["expected"])
        errors = case.get("errors", [])
        if not errors:
            result = "left unchanged" if written == wanted else "wrongly changed"
        elif written == wanted:
            result = "fixed"
        elif "kind" in case:  # a grammar case: its mistake may be a missing or an extra word
            result = "left wrong" if written == words(case["input"]) else "changed another way"
        elif any(wrong in written and wrong not in wanted for wrong, _ in errors):
            result = "left wrong"
        elif all(written.count(right) >= wanted.count(right) for _, right in errors):
            result = "fixed, another word changed"
        else:
            result = "changed to the wrong word"
        tally[case["group"]][result] += 1
        examples[result].append(f'{case["input"]} -> {output}')
    for group, results in sorted(tally.items()):
        total = sum(results.values())
        print(f"{group} ({total}):")
        for result, count in results.most_common():
            print(f"  {result}: {count} ({100 * count / total:.1f}%)")
    for result, lines in examples.items():
        for line in lines[:show]:
            print(f"[{result}] {line}")


if __name__ == "__main__":
    main()
