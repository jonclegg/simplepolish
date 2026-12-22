#!/usr/bin/env python3
"""Runs Big Polish test cases through a running llama-server and saves the outputs.

Usage:
  python3 evaluate.py --server http://127.0.0.1:8080 --out OUT_DIR \
    --cases names=names.json --cases jfleg=jfleg.json ...

Each case file is a JSON list of objects with an "input" field. Writes
OUT_DIR/NAME.json, a list of outputs in case order. A file that already
exists is skipped, and a set's finished chunks are kept in NAME.partial.json,
so a rerun picks up where a lost box stopped.
"""
import argparse
import concurrent.futures
import json
import pathlib
import time
import urllib.request


def polish(server, prompt, plain, text):
    body = json.dumps({
        "messages": [
            {"role": "system", "content": prompt},
            {"role": "user", "content": text if plain else f"<text>{text}</text>"},
        ],
        "temperature": 0,
        "max_tokens": max(64, len(text) // 2 + 64),
        "chat_template_kwargs": {"enable_thinking": False},
    }).encode()
    request = urllib.request.Request(f"{server}/v1/chat/completions", body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=900) as response:
        answer = json.load(response)
    content = answer["choices"][0]["message"]["content"].strip()
    return content.removeprefix("<text>").removesuffix("</text>").strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--cases", action="append", required=True)
    parser.add_argument("--prompt", type=pathlib.Path, default=pathlib.Path(__file__).parent / "prompt.txt")
    parser.add_argument("--plain", action="store_true", help="send the text without <text> tags, as the half-size model was trained")
    parser.add_argument("--parallel", type=int, default=16)
    arguments = parser.parse_args()
    prompt = arguments.prompt.read_text(encoding="utf-8").strip()
    out = pathlib.Path(arguments.out)
    out.mkdir(parents=True, exist_ok=True)
    for spec in arguments.cases:
        name, path = spec.split("=", 1)
        target = out / f"{name}.json"
        if target.exists():
            print(f"{name}: already done")
            continue
        cases = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
        started = time.time()
        # Finished chunks are kept in a partial file that box.sh copies to S3, so
        # a lost Spot box redoes at most one chunk.
        partial = out / f"{name}.partial.json"
        outputs = json.loads(partial.read_text(encoding="utf-8")) if partial.exists() else []
        with concurrent.futures.ThreadPoolExecutor(arguments.parallel) as pool:
            for start in range(len(outputs), len(cases), 500):
                chunk = cases[start:start + 500]
                outputs += pool.map(lambda case: polish(arguments.server, prompt, arguments.plain, case["input"]), chunk)
                partial.write_text(json.dumps(outputs, ensure_ascii=False), encoding="utf-8")
                print(f"{name}: {len(outputs)}/{len(cases)} after {time.time() - started:.0f}s", flush=True)
        target.write_text(json.dumps(outputs, indent=1, ensure_ascii=False), encoding="utf-8")
        partial.unlink()
        print(f"{name}: {len(cases)} cases in {time.time() - started:.0f}s", flush=True)


if __name__ == "__main__":
    main()
