#!/usr/bin/env python3
"""Builds the informal English unchanged sets from GoEmotions Reddit comments.

Usage: python3 scripts/frozen/build_informal.py DATA_DIRECTORY LEXICON.tsv [--training-out OUT.jsonl]

DATA_DIRECTORY holds `goemotions-train.tsv`, `goemotions-dev.tsv` and
`goemotions-test.tsv` from Google Research's GoEmotions dataset (Demszky
et al., ACL 2020, Apache 2.0:
https://github.com/google-research/google-research/tree/master/goemotions).
LEXICON.tsv is the bundle's English word list.

It writes `informal-fitting.json`, `informal-tuning.json` and
`informal-frozen.json` into `scripts/frozen/`, each holding clean
single-sentence informal Reddit lines that contain real slang or casual
abbreviations and must be left unchanged. With `--training-out OUT.jsonl`,
it also writes the remaining clean disjoint informal sentences as
`{"noisy": text, "clean": text}` pairs for `train.py`. Every split choice is
made from a SHA-256 hash of the text, so the same downloads give the same
files.
"""
import collections
import hashlib
import json
import pathlib
import re
import sys

# Real slang and casual abbreviations people type on phones and forums.
INFORMAL_WORDS = {
    "lol", "lmao", "btw", "imo", "imho", "tbh", "ngl", "idk", "wtf", "omg",
    "cuz", "cos", "thru", "fav", "fave", "def", "prolly", "gonna", "wanna",
    "kinda", "sorta", "gotta", "lemme", "dunno", "bruh", "bro", "dude", "yep",
    "nope", "pls", "plz", "thx", "nvm", "asap", "fyi", "smh", "irl", "sus",
    "mid", "retro", "prod", "cap", "vibe", "vibes", "yall", "nah", "meh",
    "ugh", "haha", "hahaha", "yay", "aww", "bc", "rn", "af", "kpop", "gma",
    "repo", "devs", "pics", "vids", "txt", "msg", "oof", "tldr", "brb", "jk",
}

# Sentences with missing apostrophes should be fixed, so leave them out of an
# unchanged set.
MISSING_APOSTROPHES = {
    "im", "ive", "id", "dont", "doesnt", "dosent", "didnt", "cant", "wont",
    "isnt", "arent", "wasnt", "werent", "havent", "hasnt", "hadnt", "wouldnt",
    "couldnt", "shouldnt", "mustnt", "youre", "youve", "youll", "youd",
    "theyre", "theyve", "theyll", "weve", "thats", "theres", "whats", "hows",
    "whens", "whos", "heres", "wheres", "shes", "hes", "aint", "lets", "its",
}

PER_SPLIT = 300


def order(text):
    return hashlib.sha256(text.encode()).hexdigest()


def load_lexicon(path):
    words = set()
    for line in pathlib.Path(path).read_text().splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            words.add(parts[0])
    return words


def clean_informal_sentences(data_directory, lexicon):
    seen = {}
    for split in ("train", "dev", "test"):
        source = data_directory / f"goemotions-{split}.tsv"
        for line in source.read_text().splitlines():
            raw = line.split("\t")[0].strip()
            if not raw.isascii() or "[NAME]" in raw or "[RELIGION]" in raw:
                continue
            if "http" in raw or "@" in raw or "r/" in raw or "u/" in raw:
                continue
            for sentence in re.split(r"(?<=[.?!])\s+", raw):
                sentence = sentence.strip()
                if not sentence or sentence in seen:
                    continue
                if re.search(r"[a-z][A-Z]", sentence) or ".." in sentence or "!!" in sentence or "??" in sentence:
                    continue
                if any(character in sentence for character in '"<>[](){}*_~`/\\|'):
                    continue
                if not sentence[0].isupper() or sentence[-1] not in ".?!":
                    continue
                if sentence[:-1].count(".") + sentence[:-1].count("!") + sentence[:-1].count("?") > 0:
                    continue
                words = re.findall(r"[A-Za-z']+", sentence)
                if not (5 <= len(words) <= 22) or "i" in words:
                    continue
                lowered = [word.lower() for word in words]
                if set(lowered) & MISSING_APOSTROPHES:
                    continue
                matched = set(lowered) & INFORMAL_WORDS
                if not matched:
                    continue
                if not all(
                    word in lexicon or word.split("'")[0] in lexicon
                    for word in lowered
                    if word.replace("'", "").isalpha() and len(word) >= 2
                ):
                    continue
                seen[sentence] = sorted(matched)
    return sorted(seen.keys(), key=order)


def main():
    data_directory = pathlib.Path(sys.argv[1])
    lexicon = load_lexicon(sys.argv[2])
    sentences = clean_informal_sentences(data_directory, lexicon)
    assert len(sentences) >= PER_SPLIT * 3, f"only found {len(sentences)} clean informal sentences"
    splits = {
        "fitting": sentences[:PER_SPLIT],
        "tuning": sentences[PER_SPLIT:PER_SPLIT * 2],
        "frozen": sentences[PER_SPLIT * 2:PER_SPLIT * 3],
    }
    output_directory = pathlib.Path(__file__).parent
    for name, group in splits.items():
        rows = [{"group": "informal-unchanged", "input": text, "expected": text, "errors": []} for text in group]
        (output_directory / f"informal-{name}.json").write_text(json.dumps(rows, indent=1, ensure_ascii=False))
        print(f"informal-{name}.json: {len(rows)} sentences")
    if "--training-out" in sys.argv:
        training_path = pathlib.Path(sys.argv[sys.argv.index("--training-out") + 1])
        training_sentences = sentences[PER_SPLIT * 3:]
        with open(training_path, "w") as out:
            for text in training_sentences:
                out.write(json.dumps({"noisy": text, "clean": text}, ensure_ascii=False) + "\n")
        print(f"{training_path.name}: {len(training_sentences)} disjoint clean informal training sentences")
    tally = collections.Counter(
        word for text in sentences[:PER_SPLIT * 3]
        for word in set(re.findall(r"[a-z]+", text.lower())) & INFORMAL_WORDS
    )
    print("top informal words:", dict(tally.most_common(20)))


if __name__ == "__main__":
    main()
