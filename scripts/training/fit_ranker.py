#!/usr/bin/env python3
"""Fits the small network that decides each looked-at word, from what the app itself computes.

Usage: python3 scripts/training/fit_ranker.py RANKER.json --fit CASES.json=CANDIDATES.json ... --tune CASES.json=CANDIDATES.json ... [--shipped OLD_RANKER.json]

Each CANDIDATES.json is written by the app's code for its CASES.json:

    run-english BUNDLE CASES.json OUTPUTS.json --spelling-only --candidates CANDIDATES.json --every-case

so the numbers the network is fitted on are the numbers it will be given
on a phone, and spelling and grammar cases are fitted together. The network
is fitted on the --fit sets. The bar a candidate must clear is the lowest
one that leaves as much of each --tune set's clean text alone as the
shipped network in OLD_RANKER.json does (or, without --shipped, as KEPT
says: a share for each clean group, as JSON).

A looked-at word's right answer is the correction of that word when the
case's mistake is one word typed for another; every other looked-at word
should be kept.
"""
import collections
import json
import os
import random
import sys

import torch

HIDDEN = int(os.environ.get("HIDDEN", "24"))
EPOCHS, NETWORKS = 100, 5
IN_PLACE_COLUMNS = slice(32, 37)
BARS = [number / 10 for number in range(-30, 101)]


def load(named):
    """Every looked-at word of a set: (case number, typed, candidate words, their numbers, shipped scores, right answer's place or -1)."""
    cases_path, candidates_path = named.split("=")
    cases = json.load(open(cases_path))
    words = []
    for word in json.load(open(candidates_path)):
        case = cases[word["case"]]
        wanted = {wrong.lower(): right.lower() for wrong, right in case.get("errors", []) if wrong and right and " " not in wrong + right}
        names = [candidate["word"] for candidate in word["candidates"]]
        if not names:
            continue
        right = wanted.get(word["typed"].lower())
        target = next((place for place, name in enumerate(names) if right and name.lower() == right), -1)
        words.append((word["case"], word["typed"], names, torch.tensor([candidate["numbers"] for candidate in word["candidates"]], dtype=torch.float32),
                      [candidate["score"] for candidate in word["candidates"]], target))
    return cases, words


class Network(torch.nn.Module):
    def __init__(self, size):
        super().__init__()
        self.a, self.b = torch.nn.Linear(size, HIDDEN), torch.nn.Linear(HIDDEN, 1)

    def forward(self, numbers):
        return self.b(torch.tanh(self.a(numbers))).squeeze(-1)


def fit(words, seed):
    torch.manual_seed(seed)
    network = Network(words[0][3].shape[1])
    optimizer = torch.optim.Adam(network.parameters(), lr=0.01, weight_decay=1e-4)
    order, rng = list(range(len(words))), random.Random(seed)
    zero = torch.zeros(1)
    for _ in range(EPOCHS):
        rng.shuffle(order)
        for start in range(0, len(order), 64):
            batch = order[start:start + 64]
            combined = torch.cat([words[at][3] for at in batch], dim=0)
            all_scores = network(combined)
            offset = 0
            loss = 0
            for at in batch:
                *_, numbers, _, target = words[at]
                count = numbers.shape[0]
                scores = torch.cat([zero, all_scores[offset:offset + count]])  # choice 0 is to keep the typed word
                loss = loss + torch.nn.functional.cross_entropy(scores[None], torch.tensor([target + 1]))
                offset += count
            optimizer.zero_grad()
            loss.backward()
            optimizer.step()
    return network


def results(cases, words, scores_of, bar):
    """For each group, the share of cases the spelling stage alone gets right: clean text left alone, a one-word mistake replaced by its correction and nothing else."""
    changed, fixed = collections.defaultdict(int), collections.defaultdict(int)
    for word in words:
        scores = scores_of(word)
        best = max(range(len(scores)), key=scores.__getitem__)
        if scores[best] > bar:
            changed[word[0]] += 1
            fixed[word[0]] += best == word[5]
    right, total = collections.Counter(), collections.Counter()
    for number, case in enumerate(cases):
        total[case["group"]] += 1
        if not case.get("errors"):
            right[case["group"]] += changed[number] == 0
        else:
            right[case["group"]] += changed[number] == fixed[number] == len(case["errors"])
    return {group: right[group] / total[group] for group in total}, {case["group"] for case in cases if not case.get("errors")}


def zero_in_place(words):
    """Copies words with the five in-place verification columns (32..36) zeroed for Stage-1 pre-ranker training."""
    masked = []
    for case_number, typed, names, numbers, shipped, target in words:
        copy = numbers.clone()
        copy[:, IN_PLACE_COLUMNS] = 0.0
        masked.append((case_number, typed, names, copy, shipped, target))
    return masked


def serialize(networks):
    return [{"a_weight": network.a.weight.tolist(), "a_bias": network.a.bias.tolist(),
             "b_weight": network.b.weight.tolist(), "b_bias": network.b.bias.tolist()} for network in networks]


def main():
    arguments = sys.argv[2:]
    sets = {"--fit": [], "--tune": [], "--shipped": []}
    for argument in arguments:
        if argument in sets:
            current = sets[argument]
        else:
            current.append(argument)
    fitting = [word for named in sets["--fit"] for word in load(named)[1]]
    tuning = [load(named) for named in sets["--tune"]]
    print(f"{len(fitting):,} looked-at words to fit on, {sum(word[5] >= 0 for word in fitting):,} with the right word among the candidates (hidden={HIDDEN})")
    pre_networks = [fit(zero_in_place(fitting), seed) for seed in range(101, 101 + NETWORKS)]
    networks = [fit(fitting, seed) for seed in range(1, NETWORKS + 1)]

    def new_scores(word):
        with torch.no_grad():
            return torch.stack([network(word[3]) for network in networks]).mean(0).tolist()

    limits = json.loads(os.environ.get("KEPT", "{}"))
    if sets["--shipped"]:
        shipped = json.load(open(sets["--shipped"][0]))
        shipped_width = len(shipped["nets"][0]["a_weight"][0])
        current_width = fitting[0][3].shape[1]
        assert shipped_width == current_width, (
            f"--shipped ranker expects {shipped_width} numbers, but candidates have {current_width}; pass KEPT instead"
        )
        shipped_bar = shipped["bar"]
        for cases, words in tuning:
            shares, clean = results(cases, words, lambda word: word[4], shipped_bar)
            print("shipped network:", {group: round(share, 3) for group, share in sorted(shares.items())})
            limits.update({group: shares[group] for group in clean if group not in limits})
    for bar in BARS:
        measured = [results(cases, words, new_scores, bar) for cases, words in tuning]
        if all(shares[group] >= limits.get(group, 0) for shares, clean in measured for group in clean):
            break
    else:
        sys.exit("no bar leaves enough clean text alone")
    for shares, _ in measured:
        print(f"new network, bar {bar}:", {group: round(share, 3) for group, share in sorted(shares.items())})
    with open(sys.argv[1], "w") as output_file:
        json.dump({"bar": bar, "pre_nets": serialize(pre_networks), "nets": serialize(networks)}, output_file)


if __name__ == "__main__":
    main()
