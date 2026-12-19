#!/usr/bin/env python3
"""Counts how often the app's name check (BigPolish.changedNames in
App/BigPolish.swift, mirrored here) would reject a model's answers.

Usage: python3 name_check.py CASES_DIR OUTPUTS_DIR

A name is a capitalized word that doesn't start a sentence. An answer is
rejected when it adds or drops a name with no counterpart on the other side:
the same word ignoring case and apostrophes, or a close spelling of it.
"""
import json
import re
import sys

TOKEN = re.compile(r"[^\W\d_]+(?:['’-][^\W\d_]+)*|[.!?:;\n\"“”(]")
SENTENCE_BREAKS = '.!?:\n"“”('


def edit_distance(first, second):
    previous_row = list(range(len(second) + 1))
    for row, first_letter in enumerate(first, 1):
        current_row = [row]
        for column, second_letter in enumerate(second, 1):
            current_row.append(min(previous_row[column] + 1, current_row[column - 1] + 1,
                                   previous_row[column - 1] + (first_letter != second_letter)))
        previous_row = current_row
    return previous_row[-1]


def is_letter_before_period(tokens, position):
    return (0 <= position and position + 1 < len(tokens) and tokens[position + 1] == "."
            and len(tokens[position]) == 1 and tokens[position].isupper())


def names(text):
    found = []
    at_sentence_start = True
    tokens = TOKEN.findall(text)
    for index, token in enumerate(tokens):
        # J.K. Rowling: a capital and a period next to another such pair is an initial.
        if token == "." and is_letter_before_period(tokens, index - 1) and (
                is_letter_before_period(tokens, index - 3) or is_letter_before_period(tokens, index + 1)):
            continue
        if token in SENTENCE_BREAKS:
            at_sentence_start = True
            continue
        if token == ";":
            continue
        if not at_sentence_start and any(letter.isupper() for letter in token) and not re.match(r"I(['’].*)?$", token):
            found.append(token)
        at_sentence_start = False
    return found


def normalized(word):
    return re.sub(r"['’]", "", word.lower())


def words(text):
    return [normalized(token) for token in TOKEN.findall(text) if token[0].isalpha()]


def has_counterpart(name, pool):
    name = normalized(name)
    return any(name == word or (len(name) > 3 and edit_distance(name, word) <= max(1, len(name) // 3)) for word in pool)


def changed_names(source, answer):
    source_words, answer_words = words(source), words(answer)
    shouting = sum(1 for token in TOKEN.findall(source) if len(token) > 1 and token.isupper()) >= 3
    added = [name for name in names(answer) if not has_counterpart(name, source_words)]
    dropped = [name for name in names(source) if not has_counterpart(name, answer_words) and not (shouting and name.isupper())]
    return added + dropped


def main():
    cases_dir, outputs_dir = sys.argv[1], sys.argv[2]
    total = rejected = 0
    for name in ["spelling-frozen", "grammar-frozen", "informal-frozen", "jfleg", "names"]:
        cases = json.load(open(f"{cases_dir}/{name}.json"))
        outputs = json.load(open(f"{outputs_dir}/{name}.json"))
        count = 0
        for case, output in zip(cases, outputs, strict=True):
            total += 1
            changed = changed_names(case["input"], output)
            if changed:
                count += 1
                if count <= 5:
                    print(f"{name} | {changed} | {case['input'][:100]} -> {output[:100]}")
        rejected += count
        print(f"{name}: rejected {count} of {len(cases)}")
    print(f"total: rejected {rejected} of {total}")


if __name__ == "__main__":
    main()
