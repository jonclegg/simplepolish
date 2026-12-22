#!/usr/bin/env python3
"""Mixes the training pairs for the half-size Big Polish model.

Usage: python3 prepare.py DATA_DIRECTORY CASES_DIRECTORY TEACHER.json OUTPUT.jsonl
           [--teacher-copies N] [--fraction F]

DATA_DIRECTORY holds pairs.jsonl.gz (scripts/training/generate.py plus
phone_pairs.py), realword-pairs.jsonl.gz, c4-pairs-30m.jsonl.gz and
informal-pairs.jsonl. CASES_DIRECTORY holds every tuning and final case file,
read only to keep their sentences out of training. TEACHER.json is
teacher_filter.py's output. All sources allow commercial use.
"""
import argparse
import collections
import gzip
import json
import pathlib
import random
import re

from protected import protect

FROZEN = pathlib.Path(__file__).parent.parent.parent / "frozen"
# Sentences taken from each source, as (with mistakes, already correct).
SINGLES = {"phone": (70000, 4000), "tatoeba": (22000, 8000), "stackexchange": (32000, 14000)}
REALWORD = 15000
WEB = 50000
PROTECTED = 10000
FILLED = 4000
PHONE_ATTEMPTS_PER_SENTENCE = 60
# Shorter sentences inside a longer test text are mostly stock phrases, such as "What should I do?"
HELD_OUT_SENTENCE_WORDS = 6
# Share of sentences joined into longer texts, because people polish whole messages.
SHARE_JOINED = 0.45


def key(text):
    return " ".join(re.findall(r"[a-z0-9']+", text.lower().replace("’", "'")))


def read_pairs(path):
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8") as file:
        for line in file:
            yield json.loads(line)


def held_out(cases_directory, data_directory):
    """Every text of every test and tuning set and the longer sentences in it, as typed and as corrected.

    The fitting sets are for training, so they are not held out."""
    held = set()
    files = [*cases_directory.glob("*.json"), *FROZEN.glob("*.json"), *data_directory.glob("*.json")]
    for path in files:
        if "fitting" in path.name:
            continue
        for case in json.loads(path.read_text(encoding="utf-8")):
            for text in [case["input"], case.get("expected", ""), *case.get("references", [])]:
                held.add(key(text))
                sentences = (key(sentence) for sentence in re.split(r"(?<=[.?!])\s+|\n+", text))
                held.update(sentence for sentence in sentences if len(sentence.split()) >= HELD_OUT_SENTENCE_WORDS)
    for name in ["held-out", "tuning"]:
        path = FROZEN / f"{name}-sentences.txt"
        held.update(key(line) for line in path.read_text(encoding="utf-8").splitlines())
    held.discard("")
    return held


def by_opening(held):
    """The held-out sentences of four words or more, listed under their first four words."""
    openings = collections.defaultdict(list)
    for sentence in held:
        words = sentence.split()
        if len(words) >= 4:
            openings[tuple(words[:4])].append(sentence)
    return openings


def contains_held_out(text, held, openings):
    """Whether a text is a held-out sentence, or has one of four words or more anywhere inside it."""
    words = key(text).split()
    if " ".join(words) in held:
        return True
    return any((" ".join(words[start:]) + " ").startswith(sentence + " ")
               for start in range(len(words) - 3) for sentence in openings.get(tuple(words[start:start + 4]), ()))


def sample(generator, items, count):
    return generator.sample(items, min(count, len(items)))


def join(generator, pairs):
    """Joins neighbouring pairs into texts of two to eight sentences, some with line breaks."""
    texts, index = [], 0
    while index < len(pairs):
        group = pairs[index:index + generator.randint(2, 8)]
        index += len(group)
        # A sentence with no ending would run into the next, where the right correction is unclear.
        separators = [generator.choices([" ", "\n", "\n\n"], [6, 1, 1])[0] for _ in group]
        noisy = clean = ""
        for (typed, meant), separator in zip(group, separators, strict=True):
            noisy += typed + separator
            clean += meant + separator
        texts.append((noisy.strip(), clean.strip()))
    return texts


def with_fillers(generator, clean):
    """A correct sentence with "um", "uh" and stuttered words in it."""
    result = []
    for word in clean.split(" "):
        if generator.random() < 0.12:
            result.append(generator.choice(["um", "uh", "er", "um,", "uh,"]))
        result.append(word)
        if word.isalpha() and generator.random() < 0.05:
            result.append(word)
    noisy = " ".join(result)
    return noisy if noisy != clean else "um " + noisy


def main():
    parser = argparse.ArgumentParser()
    for name in ("data", "cases", "teacher", "output"):
        parser.add_argument(name, type=pathlib.Path)
    parser.add_argument("--teacher-copies", type=int, default=1, help="times each teacher example is used; 0 leaves them out")
    parser.add_argument("--fraction", type=float, default=1.0, help="share of the finished mix to keep, for short trial runs")
    arguments = parser.parse_args()
    data, cases, output = arguments.data, arguments.cases, arguments.output
    generator = random.Random(20261221)
    held = held_out(cases, data)
    openings = by_opening(held)
    dropped = collections.Counter()

    def allowed(pair, source):
        if contains_held_out(pair["noisy"], held, openings) or contains_held_out(pair["clean"], held, openings):
            dropped[source] += 1
            return False
        return 0 < len(pair["clean"]) < 700

    mistakes, correct = collections.defaultdict(list), collections.defaultdict(list)
    attempts = collections.Counter()
    typed_as = collections.defaultdict(list)
    for pair in read_pairs(data / "pairs.jsonl.gz"):
        source = pair["source"]
        # A tenth of the generated pairs is plenty to sample from.
        if source != "phone" and generator.random() > 0.1:
            continue
        if not allowed(pair, source):
            continue
        for typed, meant in pair["errors"]:
            if len(typed_as[meant.lower()]) < 200:
                typed_as[meant.lower()].append(typed.lower())
        if pair["noisy"] == pair["clean"]:
            correct[source].append((pair["noisy"], pair["clean"]))
        else:
            mistakes[source].append((pair["noisy"], pair["clean"]))

    singles = []
    generator.shuffle(mistakes["phone"])
    phone = []
    for pair in mistakes["phone"]:
        attempts[pair[1]] += 1
        if attempts[pair[1]] <= PHONE_ATTEMPTS_PER_SENTENCE:
            phone.append(pair)
    mistakes["phone"] = phone
    counts = collections.Counter()
    for source, (wrong_count, right_count) in SINGLES.items():
        for picked in (sample(generator, mistakes[source], wrong_count), sample(generator, correct[source], right_count)):
            singles += picked
            counts[source] += len(picked)

    realword = [(pair["noisy"], pair["clean"]) for pair in read_pairs(data / "realword-pairs.jsonl.gz") if allowed(pair, "realword")]
    web = [(pair["noisy"], pair["clean"]) for index, pair in enumerate(read_pairs(data / "c4-pairs-30m.jsonl.gz"))
           if index % 20 == 0 and allowed(pair, "web") and " :" not in pair["clean"] and ".." not in pair["clean"]]
    casual = [(pair["noisy"], pair["clean"]) for pair in read_pairs(data / "informal-pairs.jsonl") if allowed(pair, "casual")]

    def mistype(text):
        """The casual sentence with one or two of its words typed the way people mistyped them."""
        words = text.split(" ")
        places = [index for index, word in enumerate(words) if typed_as.get(word.lower()) and len(word) > 2]
        for index in sample(generator, places, generator.randint(1, 2)):
            words[index] = generator.choice(typed_as[words[index].lower()])
        return " ".join(words)

    casual_mistyped = [(mistype(clean), clean) for _, clean in casual]
    extra = {"realword": sample(generator, realword, REALWORD), "web": sample(generator, web, WEB),
             "casual": casual * 2, "casual mistyped": casual_mistyped}
    # Mistakes to fix beside a link, number or name to leave alone.
    typed_wrong = [pair for source in ("phone", "tatoeba", "stackexchange") for pair in mistakes[source][-60000:]]
    extra["protected"] = [protect(generator, *pair) for pair in sample(generator, typed_wrong, PROTECTED)]
    extra["fillers"] = [(with_fillers(generator, clean), clean) for _, clean in sample(generator, correct["stackexchange"] + correct["tatoeba"] + casual, FILLED)]
    for name, pairs in extra.items():
        singles += pairs
        counts[name] += len(pairs)

    generator.shuffle(singles)
    joined_count = int(len(singles) * SHARE_JOINED)
    texts = singles[joined_count:] + join(generator, singles[:joined_count])
    generator.shuffle(texts)
    teacher = [(row["input"], row["output"]) for row in json.loads(arguments.teacher.read_text(encoding="utf-8"))
               if allowed({"noisy": row["input"], "clean": row["output"]}, "teacher")]
    texts += teacher * arguments.teacher_copies
    counts["teacher"] = len(teacher) * arguments.teacher_copies
    generator.shuffle(texts)
    texts = texts[:round(len(texts) * arguments.fraction)]
    with open(output, "w", encoding="utf-8") as file:
        for noisy, clean in texts:
            file.write(json.dumps({"input": noisy, "output": clean}, ensure_ascii=False) + "\n")
    print("before the fraction:", dict(counts), "| dropped as test sentences:", dict(dropped))
    print(f"{len(texts)} texts, {sum(len(noisy) + len(clean) for noisy, clean in texts) / 1e6:.1f}M characters")


if __name__ == "__main__":
    main()
