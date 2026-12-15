#!/usr/bin/env python3
"""Collects real typing mistakes for training: what people typed next to the
word they meant, with how often each happened.

Usage: python3 scripts/training/typo_tables.py DATA_DIRECTORY OUTPUT_DIRECTORY

Reads the same downloads as scripts/frozen/build.py. Nothing from the frozen
test set is used: phone sentences in held-out-sentences.txt are skipped, and
no mistake is kept for a word in held-out-words.txt.

Writes typos.tsv (intended word, typed word, count, source),
listed-misspellings.txt (every wrong spelling in the Wikipedia and TOEFL
lists, used only to keep misspelled text out of the clean side) and
typing-statistics.json (how many slips a wrong word has and of which kinds),
which the generator uses to invent mistakes for words the table lacks.
"""
import collections
import csv
import difflib
import json
import pathlib
import re
import sys

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
POSITION = {key: (column + 0.5 * row, row) for row, keys in enumerate(ROWS) for column, key in enumerate(keys)}


def words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'").replace("\x92", "'"))


def neighbours(first, second):
    if first not in POSITION or second not in POSITION:
        return False
    (x1, y1), (x2, y2) = POSITION[first], POSITION[second]
    return abs(x1 - x2) <= 1.1 and abs(y1 - y2) <= 1


def slips(wrong, right):
    """The letter-level changes that turn the intended word into the typed one."""
    best = changes(wrong, right)
    for at in range(len(right) - 1):
        if right[at] != right[at + 1]:
            # Two letters typed in the wrong order are one slip, not a dropped and an extra letter.
            rest = changes(wrong, right[:at] + right[at + 1] + right[at] + right[at + 2:])
            if len(rest) + 1 < len(best):
                best = ["swap"] + rest
    return best


def changes(wrong, right):
    kinds = []
    matcher = difflib.SequenceMatcher(None, right, wrong, autojunk=False)
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        meant, typed = right[i1:i2], wrong[j1:j2]
        if tag == "equal":
            continue
        if len(meant) == 2 and typed == meant[::-1]:
            kinds.append("swap")
        elif tag == "delete":
            kinds += ["drop"] * len(meant)
        elif tag == "insert":
            kinds += ["double" if typed[k] in (wrong[j1 + k - 1:j1 + k] + right[i1:i1 + 1]) else "extra" for k in range(len(typed))]
        else:
            paired = min(len(meant), len(typed))
            kinds += ["neighbour" if neighbours(a, b) else "other" for a, b in zip(meant, typed)]
            kinds += ["drop"] * (len(meant) - paired) + ["extra"] * (len(typed) - paired)
    return kinds


def main():
    data, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    output.mkdir(parents=True, exist_ok=True)
    held_words = set((FROZEN / "held-out-words.txt").read_text().split("\n") + (FROZEN / "tuning-words.txt").read_text().split("\n") + (FROZEN / "fitting-words.txt").read_text().split("\n"))
    held_sentences = set((FROZEN / "held-out-sentences.txt").read_text().split("\n")
                         + (FROZEN / "tuning-sentences.txt").read_text().split("\n") + (FROZEN / "fitting-sentences.txt").read_text().split("\n"))
    counts = collections.Counter()
    listed = set()
    csv.field_size_limit(1 << 30)

    def add(wrong, right, source, minimum=0.4):
        if source in ("wikipedia", "toefl-spell") and re.fullmatch(r"[a-z]+", wrong):
            listed.add(wrong)  # every listed wrong spelling, held-out words included, for cleaning the source text only
        if wrong == right or right in held_words or not right.replace("'", "").isalpha():
            return
        if not wrong or not re.fullmatch(r"[a-z']+", wrong):
            return
        if difflib.SequenceMatcher(None, wrong, right, autojunk=False).ratio() < minimum:
            return
        # Lined-up words from the phone study include skipped and reworded
        # words. Keep those where no more than half the letters are wrong.
        if minimum and len(slips(wrong, right)) > max(1, (len(right) + 1) // 2):
            return
        counts[(right, wrong, source)] += 1

    with open(data / "ite/sentences.csv", newline="") as file:
        targets = {row["SENTENCE_ID"]: row["SENTENCE"].strip() for row in csv.DictReader(file)}
    usable = {key for key, text in targets.items() if text not in held_sentences}
    # What was still wrong when the sentence was submitted, autocorrect included.
    with open(data / "ite/test_sections_labeled.csv", newline="") as file:
        for row in csv.DictReader(file):
            if row["SENTENCE_ID"] not in usable:
                continue
            wanted, written = words(targets[row["SENTENCE_ID"]]), words(row["USER_INPUT"])
            if len(wanted) == len(written):
                for wrong, right in zip(written, wanted):
                    add(wrong, right, "phone-submitted")
    # What was typed before autocorrect stepped in.
    with open(data / "ite/ac_words_en.csv", newline="") as file:
        for row in csv.DictReader(file):
            if row["SENTENCE_ID"] in usable:
                typed, meant = words(row["TYPED_WORD"]), words(row["ORIGINAL_WORD"])
                if len(typed) == 1 and len(meant) == 1:
                    add(typed[0], meant[0], "phone-before-autocorrect", minimum=0.5)
    for line in (data / "wikipedia/for_machines.txt").read_text().splitlines():
        wrong, arrow, right = line.strip().partition("->")
        if arrow and "," not in right:
            add(wrong.strip().lower(), right.strip().lower(), "wikipedia", minimum=0)
    with open(data / "toefl/Annotations.tsv", newline="") as file:
        for row in csv.DictReader(file, delimiter="\t"):
            if row["Type"] == "M":
                add(row["Misspelling"].lower(), row["Correction"].lower(), "toefl-spell", minimum=0)

    (output / "listed-misspellings.txt").write_text("\n".join(sorted(listed)) + "\n")
    with open(output / "typos.tsv", "w") as file:
        for (right, wrong, source), count in sorted(counts.items()):
            file.write(f"{right}\t{wrong}\t{count}\t{source}\n")

    statistics = {}
    for source in sorted({key[2] for key in counts}):
        number, kinds = collections.Counter(), collections.Counter()
        for (right, wrong, origin), count in counts.items():
            if origin == source:
                found = slips(wrong, right)
                number[min(len(found), 5)] += count
                kinds.update({kind: count * found.count(kind) for kind in set(found)})
        total, all_kinds = sum(number.values()), sum(kinds.values())
        statistics[source] = {
            "mistakes": total,
            "slips_per_word": {str(n): round(number[n] / total, 4) for n in sorted(number)},
            "kinds": {kind: round(count / all_kinds, 4) for kind, count in kinds.most_common()},
        }
    (output / "typing-statistics.json").write_text(json.dumps(statistics, indent=2) + "\n")
    print(json.dumps(statistics, indent=1))
    print(len(counts), "distinct mistakes")


if __name__ == "__main__":
    main()
