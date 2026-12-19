#!/usr/bin/env python3
"""Downloads the JFLEG test set (awkward learner sentences with four fluent
rewrites each) and writes it, detokenized, as JSON cases.

JFLEG (Napoles, Sakaguchi and Tetreault, 2017) is CC BY-NC-SA 4.0, so the
output stays out of Git. Usage: python3 build_jfleg.py OUT.json
"""
import json
import re
import sys
import urllib.request

BASE = "https://raw.githubusercontent.com/keisks/jfleg/master/test/"


def fetch(name):
    with urllib.request.urlopen(BASE + name) as response:
        return response.read().decode("utf-8").splitlines()


def detokenize(text):
    text = re.sub(r" ([.,!?;:%)\]])", r"\1", text.strip())
    text = re.sub(r"([(\[$]) ", r"\1", text)
    text = re.sub(r" (n't|'s|'re|'ve|'ll|'d|'m)\b", r"\1", text)
    text = re.sub(r'" (.*?) "', r'"\1"', text)
    return re.sub(r"\s+", " ", text)


def main():
    sources = fetch("test.src")
    references = [fetch(f"test.ref{index}") for index in range(4)]
    cases = [
        {
            "group": "jfleg",
            "input": detokenize(source),
            "references": [detokenize(reference[row]) for reference in references],
        }
        for row, source in enumerate(sources)
    ]
    with open(sys.argv[1], "w", encoding="utf-8") as handle:
        json.dump(cases, handle, indent=1)
    print(f"{len(cases)} cases")


if __name__ == "__main__":
    main()
