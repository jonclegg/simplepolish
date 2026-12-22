#!/usr/bin/env python3
"""Asks a model behind llama-server which of two corrections is better, without saying whose they are.

Usage: python3 judge.py SERVER CASES.json FIRST.json SECOND.json OUTPUT.json

Each pair is judged twice with the order swapped. It counts as a win only when
both verdicts agree; otherwise it is a tie. Identical answers are ties.
"""
import concurrent.futures
import json
import pathlib
import sys
import urllib.request

PROMPT = """Someone wrote ORIGINAL. Two editors corrected it. Pick the better correction.
First, meaning: a correction that changes, adds or drops information is worse than one that keeps it all.
Then, English: the text should have no mistakes and read naturally to a native speaker.
Then, restraint: changes that weren't needed count against it.
Reply with one word: A, B or TIE.

ORIGINAL:
{original}

A:
{a}

B:
{b}"""


def ask(server, original, a, b):
    body = json.dumps({"messages": [{"role": "user", "content": PROMPT.format(original=original, a=a, b=b)}], "temperature": 0,
                       "max_tokens": 5, "chat_template_kwargs": {"enable_thinking": False}}).encode()
    request = urllib.request.Request(f"{server}/v1/chat/completions", body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=900) as response:
        verdict = json.load(response)["choices"][0]["message"]["content"].strip().upper().rstrip(".")
    if verdict not in ("A", "B", "TIE"):
        raise SystemExit(f"unexpected verdict: {verdict!r}")
    return verdict


def main():
    server = sys.argv[1]
    cases, first, second = (json.loads(pathlib.Path(path).read_text(encoding="utf-8")) for path in sys.argv[2:5])

    def compare(item):
        case, one, two = item
        if one == two:
            return "same"
        verdicts = ask(server, case["input"], one, two), ask(server, case["input"], two, one)
        return {("A", "B"): "first", ("B", "A"): "second"}.get(verdicts, "tie")

    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        results = list(pool.map(compare, zip(cases, first, second, strict=True)))
    pathlib.Path(sys.argv[5]).write_text(json.dumps(results), encoding="utf-8")
    print(sys.argv[3], "vs", sys.argv[4], {result: results.count(result) for result in ("first", "second", "tie", "same")}, flush=True)


if __name__ == "__main__":
    main()
