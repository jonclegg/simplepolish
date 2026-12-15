#!/usr/bin/env python3
"""Writes training pairs: a clean sentence and the same sentence with typing
mistakes put in.

Usage: python3 scripts/training/generate.py DATA_DIRECTORY TABLES_DIRECTORY OUTPUT.jsonl

DATA_DIRECTORY holds tatoeba-full/eng_sentences.tsv.bz2 (CC BY 2.0 FR) and
stackexchange/paragraphs.txt from stack_exchange.py (CC BY-SA 4.0).
TABLES_DIRECTORY holds the output of typo_tables.py. Each line of the output
is {"source", "noisy", "clean", "errors": [[typed, intended], ...], "edits":
[kind, ...]}. "errors" are the misspelled words and "edits" the other
mistakes. Stack Exchange text is one to three neighbouring sentences.

Four kinds of misspelling:
  real         a mistake someone made on this exact word, from typos.tsv
  slips        one to five slips of the kinds and rates in typing-statistics.json
  disaster     a longer word typed mostly wrong: three to six slips at once
  autocorrect  a different real word that starts the same way, as a phone
               substitutes for a badly typed one ("accords" for "across")
  neighbour    a real word one or two letters away ("carrier" for "career"),
               which only the sentence can show to be wrong
The shares are set so that check.py's comparison with real phone mistakes,
which the generator never sees, comes out close.

Other mistakes change a word only where the result is wrong whatever the
writer meant, so the model is never taught to change a correct sentence:
  confusable     "there" for "their", "should of" for "should have"
  agreement      "he walk", "they was", "two dog", "a dogs"
  verb form      "can works", "have went", "is go"
  article        "a" for "an"
  missing word   a dropped "the", "to", "is" ...
  doubled word   "the the"
  missing space  "alot"
and capitals, apostrophes, commas, full stops and run-on sentences.
About three texts in ten are left clean. Words and sentences held out
for the frozen test set are never used. The same inputs give the same file.
"""
import bz2
import collections
import difflib
import hashlib
import json
import pathlib
import random
import re
import sys

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
CLEAN_SHARE = 0.30
COPIES = {"tatoeba": 2, "stackexchange": 1}
SENTENCES_PER_TEXT = [(1, 0.60), (2, 0.25), (3, 0.15)]
MISSPELLINGS_PER_TEXT = [(0, 0.20), (1, 0.48), (2, 0.21), (3, 0.11)]
OTHER_MISTAKES_PER_TEXT = [(0, 0.55), (1, 0.33), (2, 0.12)]
OTHER_MISTAKES = [("confusable", 0.30), ("agreement", 0.25), ("verb form", 0.12), ("missing word", 0.12),
                  ("missing space", 0.06), ("doubled word", 0.03), ("article", 0.05)]
# Chance of each for a text that is not left clean.
LOWERCASE_START, LOWERCASE_ALL, LOWERCASE_I, LOWERCASE_NAME = 0.10, 0.06, 0.05, 0.05
NO_FINAL_PUNCTUATION, NO_COMMA, NO_APOSTROPHES, RUN_ON = 0.15, 0.08, 0.10, 0.12
WORDS_PER_MISTAKE = 5  # at most one misspelling and one other mistake for every this many words
MISSPELLING_RATIO = 50  # a known wrong spelling this much rarer than the right one is a mistake in the source
REAL_SHARE = 0.45
DISASTER_SHARE = 0.20
AUTOCORRECT_SHARE = 0.10
NEIGHBOUR_SHARE = 0.12
RENAMED_SHARE = 0.7
BETWEEN = {"never", "already", "just", "ever", "not", "always", "also", "really", "still"}  # may stand between "have" and its verb
REAL_WORD_WEIGHT = 4
COMMON = 20  # times a word must appear in lower case to count as an ordinary word
CONFUSABLES = ["their there they're", "your you're", "its it's", "to too", "then than", "affect effect", "lose loose",
               "were we're where", "accept except", "who's whose", "quite quiet", "weather whether", "hear here",
               "passed past", "advice advise", "lets let's"]
PARTICIPLES = {"gone": "went", "seen": "saw", "done": "did", "taken": "took", "eaten": "ate", "written": "wrote",
               "spoken": "spoke", "broken": "broke", "chosen": "chose", "given": "gave", "known": "knew",
               "come": "came", "run": "ran", "begun": "began", "drunk": "drank", "driven": "drove", "fallen": "fell",
               "grown": "grew", "thrown": "threw", "flown": "flew"}
SINGULAR_SUBJECTS, PLURAL_SUBJECTS = {"he", "she", "it"}, {"i", "you", "we", "they"}
# "were" for "was" is left out: "if it were" and "if it was" are both written.
SINGULAR_VERBS = {"is": "are", "has": "have", "does": "do", "doesn't": "don't"}
PLURAL_VERBS = {"were": "was", "have": "has", "do": "does", "don't": "doesn't"}
ONE, SEVERAL = {"a", "an", "one", "each", "every", "another"}, {"two", "three", "four", "five", "six", "many",
                                                               "several", "few", "these", "those", "both", "multiple"}
MODALS = {"can", "will", "would", "could", "should", "must", "might", "may", "didn't", "don't", "doesn't", "won't",
          "can't", "couldn't", "wouldn't", "shouldn't"}
HAVE, BE = {"have", "has", "had", "haven't", "hasn't", "hadn't"}, {"is", "are", "was", "were", "am", "be", "been"}
# A word is dropped only where the text is wrong without it.
BEFORE_DROPPED_TO = {"want", "wants", "wanted", "need", "needs", "needed", "going", "have", "has", "had", "try",
                     "trying", "tried", "able", "used", "decided", "about"}
BEFORE_DROPPED_OF = {"lot", "lots", "kind", "sort", "because", "front", "instead", "couple", "plenty", "number", "type"}
AFTER_DROPPED_THE = {"same", "best", "worst", "first", "rest", "whole", "only"}
NOT_AFTER_DROPPED_A = {"few", "little", "lot", "bit", "couple"}
SUBJECTS = {"he", "she", "it", "i", "you", "we", "they"}
DOUBLED = {"the", "a", "an", "to", "of", "in", "on", "and", "for", "with", "at", "my", "your", "we", "you", "they",
           "but", "this", "from"}
ABBREVIATIONS = {"mr", "mrs", "ms", "dr", "st", "vs", "etc", "no", "prof"}
NAME_RATIO = 5  # a word capitalized inside sentences this often, against its lower-case count, is treated as a name
NOT_A_STEM = {"new", "her", "your", "our", "their", "good", "toward", "beside", "sometime", "mean", "doe", "the",
              "bee", "see", "even", "pas", "foo", "fee", "nee", "wee", "car", "star", "bar", "morn", "forward",
              "backward", "afterward", "upward", "downward"}
TOKEN = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
SOUNDS = [("ph", "f"), ("tion", "shun"), ("ough", "uf"), ("ei", "ie"), ("ie", "ei"), ("c", "k"), ("c", "s"),
          ("ea", "ee"), ("au", "o"), ("y", "i"), ("ps", "s"), ("ch", "k"), ("qu", "kw"), ("ou", "u"), ("ee", "ea")]


def neighbours_of(key):
    for row, keys in enumerate(ROWS):
        if key in keys:
            column = keys.index(key)
            near = [keys[c] for c in (column - 1, column + 1) if 0 <= c < len(keys)]
            for other in (row - 1, row + 1):
                if 0 <= other < len(ROWS):
                    near += [ROWS[other][c] for c in (column - 1, column, column + 1) if 0 <= c < len(ROWS[other])]
            return near
    return []


def pick(rng, weighted):
    total = sum(weight for _, weight in weighted)
    point = rng.random() * total
    for value, weight in weighted:
        point -= weight
        if point <= 0:
            return value
    return weighted[-1][0]


def slip(rng, word, kind):
    letters = [i for i, c in enumerate(word) if c.isalpha()]
    if not letters:
        return word
    at = rng.choice(letters)
    if kind == "neighbour":
        near = neighbours_of(word[at])
        return word[:at] + rng.choice(near) + word[at + 1:] if near else word
    if kind == "drop":
        return word[:at] + word[at + 1:] if len(word) > 2 else word
    if kind == "double":
        return word[:at] + word[at] + word[at:]
    if kind == "extra":
        near = neighbours_of(word[at]) or list("aeiou")
        return word[:at] + rng.choice(near) + word[at:]
    if kind == "swap":
        return word[:at] + word[at + 1:at + 2] + word[at] + word[at + 2:] if at + 1 < len(word) else word
    return word[:at] + rng.choice("abcdefghijklmnopqrstuvwxyz") + word[at + 1:]


def disaster(rng, word, kinds):
    """A long word spelled by ear and typed carelessly."""
    typed = word
    for meant, heard in rng.sample(SOUNDS, len(SOUNDS)):
        if meant in typed and rng.random() < 0.6:
            typed = typed.replace(meant, heard, 1)
            break
    for _ in range(rng.randint(3, 6)):
        typed = slip(rng, typed, pick(rng, kinds))
    return typed


def inflections(ordinary):
    """Maps a common word to its -s, -ed and -ing forms, where those are common too."""
    def common(word):
        return ordinary[word] >= COMMON

    forms = {}
    for stem in [word for word in ordinary if common(word) and len(word) >= 3 and word.isalpha()]:
        if stem in NOT_A_STEM:
            continue
        if stem.endswith("e"):
            options = {"s": [stem + "s"], "ed": [stem + "d"], "ing": [stem[:-1] + "ing"]}
        elif stem.endswith("y") and stem[-2] not in "aeiou":
            options = {"s": [stem[:-1] + "ies"], "ed": [stem[:-1] + "ied"], "ing": [stem + "ing"]}
        elif stem.endswith(("s", "x", "z", "ch", "sh", "o")):
            options = {"s": [stem + "es"], "ed": [stem + "ed"], "ing": [stem + "ing"]}
        else:
            doubled = stem + stem[-1]
            options = {"s": [stem + "s"], "ed": [stem + "ed", doubled + "ed"], "ing": [stem + "ing", doubled + "ing"]}
        found = {ending: next((form for form in spellings if common(form)), None)
                 for ending, spellings in options.items()}
        forms[stem] = {ending: form for ending, form in found.items() if form}
    return forms


def other_mistake(rng, kind, words, gaps, free, tables):
    """Makes one mistake of this kind in place. Returns whether it could."""
    lower = [word.lower() for word in words]
    forms, plural_of, ing_of, ed_of, confusable, ordinary, held_words = tables
    options = []

    def verb(stem):
        """"walk" has "walks" and "walking". "you" has only "yous"."""
        return len(forms.get(stem, {})) >= 2

    for at in free:
        word, before = lower[at], lower[at - 1] if at and gaps[at] == " " else ""
        if before in BETWEEN and at >= 2 and gaps[at - 1] == " " and lower[at - 2] in HAVE:
            before = lower[at - 2]  # "have never seen" is "have seen" for this purpose
        after = lower[at + 1] if at + 1 < len(words) and gaps[at + 1] == " " else ""
        if word in held_words:
            continue
        if kind == "confusable":
            options += [(at, other) for other in confusable.get(word, [])]
            if word == "have" and before in {"could", "should", "would", "must", "might"}:
                options += [(at, "of")] * 3
        elif kind == "agreement":
            # "I suggest that he walk", "move it forward" and "if I were"
            # are correct, so those are left alone.
            if before in SINGULAR_SUBJECTS:
                options += [(at, form) for form in (SINGULAR_VERBS.get(word), plural_of.get(word))
                            if form and (word in SINGULAR_VERBS or verb(form) and before != "it"
                                         and (at < 2 or lower[at - 2] != "that"))]
            elif before in PLURAL_SUBJECTS:
                options += [(at, form) for form in (PLURAL_VERBS.get(word), forms.get(word, {}).get("s"))
                            if form and (word in PLURAL_VERBS or verb(word)) and (before, word) != ("i", "were")]
            elif before in ONE and forms.get(word, {}).keys() == {"s"}:
                options.append((at, forms[word]["s"]))
            elif before in SEVERAL and word in plural_of and forms[plural_of[word]].keys() == {"s"}:
                options.append((at, plural_of[word]))
        elif kind == "verb form":
            if before in MODALS and verb(word):
                options += [(at, form) for form in forms.get(word, {}).values()]
            elif before in HAVE:
                options += [(at, form) for form in (PARTICIPLES.get(word), ed_of.get(word)) if form]
            elif before in BE and word in ing_of:
                options.append((at, ing_of[word]))
        elif kind == "article":
            if words[at] in ("a", "an") and at:
                options.append((at, "an" if word == "a" else "a"))
        elif kind == "missing word":
            if before and after and words[at].islower() and (
                    word == "to" and before in BEFORE_DROPPED_TO and verb(after)
                    or word == "of" and before in BEFORE_DROPPED_OF
                    or word == "the" and after in AFTER_DROPPED_THE
                    or word in ("a", "an") and after not in NOT_AFTER_DROPPED_A and before in BE
                    or word in ("is", "are", "am") and before in SUBJECTS and (at < 2 or lower[at - 2] not in BE | HAVE | MODALS)
                    or word == "be" and before in MODALS):
                options.append((at, ""))
        elif kind == "doubled word":
            if gaps[at + 1] == " " and words[at] in DOUBLED:
                options.append((at, words[at] + " " + words[at]))
        elif gaps[at + 1] == " " and at + 1 in free and (words[at] + words[at + 1]).islower() \
                and (word + lower[at + 1]).isalpha() and len(word + lower[at + 1]) <= 10 \
                and ordinary[word + lower[at + 1]] < 3 and lower[at + 1] not in held_words:  # "cannot" is not a mistake
            options.append((at, words[at] + words[at + 1]))
    if not options:
        return False
    at, typed = rng.choice(options)
    if kind == "missing word":
        gaps[at + 1] = ""
    elif kind == "missing space":
        gaps[at + 1], words[at + 1] = "", ""
        free.discard(at + 1)
    elif words[at][0].isupper():
        typed = typed[0].upper() + typed[1:]
    words[at] = typed
    free.discard(at)
    return True


def surface_mistakes(rng, words, gaps, starts, edits, plain):
    """Capitals, apostrophes, commas, full stops and run-on sentences."""
    def chance(probability, kind, possible=True):
        if possible and rng.random() < probability:
            edits.append(kind)
            return True
        return False

    # Only an ordinary word after a real sentence end: not "Dr. Smith", "NASA" or a name.
    later = [at for at in starts if at and gaps[at] == ". " and words[at].isalpha() and words[at].istitle()
             and plain(words[at].lower()) and words[at - 1].lower() not in ABBREVIATIONS and len(words[at - 1]) > 1]
    if chance(RUN_ON, "run-on", later):
        at = rng.choice(later)
        gaps[at], words[at] = " ", words[at][0].lower() + words[at][1:]
    names = [at for at in range(len(words)) if at not in starts and gaps[at] == " " and words[at].isalpha() and words[at].istitle() and len(words[at]) > 1]
    if chance(LOWERCASE_NAME, "lowercase name", names):
        at = rng.choice(names)
        words[at] = words[at].lower()
    if chance(LOWERCASE_I, "lowercase i", any(word.split("'")[0] == "I" for word in words)):
        words[:] = ["i" + word[1:] if word.split("'")[0] == "I" else word for word in words]
    if chance(NO_APOSTROPHES, "no apostrophes", any("'" in word for word in words)):
        words[:] = [word.replace("'", "") for word in words]
    commas = [at for at, gap in enumerate(gaps) if gap == ", "]
    if chance(NO_COMMA, "no comma", commas):
        gaps[rng.choice(commas)] = " "
    if chance(NO_FINAL_PUNCTUATION, "no final punctuation", gaps[-1] in (".", "?")):
        gaps[-1] = ""
    if chance(LOWERCASE_START, "lowercase start", words[0][:1].isupper()):
        words[0] = words[0][0].lower() + words[0][1:]
    if chance(LOWERCASE_ALL, "all lowercase", any(word != word.lower() for word in words)):
        words[:], gaps[:] = [word.lower() for word in words], [gap.lower() for gap in gaps]


def without_letters(word, most):
    """The word with up to `most` letters taken out, every way."""
    found, edge = {word}, {word}
    for _ in range(most):
        edge = {text[:at] + text[at + 1:] for text in edge for at in range(len(text))}
        found |= edge
    return found


def main():
    data, tables, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
    # Neither the frozen test set nor the tuning set is used.
    held_words = set((FROZEN / "held-out-words.txt").read_text().split("\n") + (FROZEN / "tuning-words.txt").read_text().split("\n") + (FROZEN / "fitting-words.txt").read_text().split("\n"))
    frozen = {case["expected"] for name in ("spelling-frozen.json", "spelling-tuning.json", "spelling-fitting.json")
              for case in json.loads((FROZEN / name).read_text())}
    frozen |= set((FROZEN / "held-out-sentences.txt").read_text().split("\n") + (FROZEN / "tuning-sentences.txt").read_text().split("\n") + (FROZEN / "fitting-sentences.txt").read_text().split("\n"))

    real = collections.defaultdict(lambda: collections.Counter())
    for line in (tables / "typos.tsv").read_text().splitlines():
        right, wrong, count, source = line.split("\t")
        # Flatten the counts so "im" doesn't crowd out everything else.
        real[right][wrong] += int(count) ** 0.5
    statistics = json.loads((tables / "typing-statistics.json").read_text())
    phone = statistics["phone-before-autocorrect"]
    slip_counts = [(int(n), share) for n, share in phone["slips_per_word"].items()]
    kinds = list(phone["kinds"].items())

    shape = re.compile(r"[A-Z][A-Za-z' ,.?!-]+")
    paragraphs = {"tatoeba": set(), "stackexchange": []}
    with bz2.open(data / "tatoeba-full/eng_sentences.tsv.bz2", "rt") as source:
        for line in source:
            clean = line.rstrip("\n").split("\t")[2].strip()
            if clean not in frozen and shape.fullmatch(clean) and 3 <= len(clean.split()) <= 30:
                paragraphs["tatoeba"].add((clean,))
    paragraphs["tatoeba"] = sorted(paragraphs["tatoeba"])
    with open(data / "stackexchange/paragraphs.txt") as source:
        for line in source:
            paragraphs["stackexchange"].append(tuple(s for s in line.rstrip("\n").split("\t") if s not in frozen))
    ordinary, checked, capitalized = collections.Counter(), collections.Counter(), collections.Counter()
    for source, group in paragraphs.items():
        for paragraph in group:
            for sentence in paragraph:
                found = re.findall(r"\b[a-z]+(?:'[a-z]+)?\b", sentence)
                ordinary.update(found)
                capitalized.update(word.lower() for word in re.findall(r"(?<=[a-z,] )[A-Z][a-z]+\b", sentence))
                if source == "tatoeba":
                    checked.update(found)
    # Stack Exchange posts have their own misspellings. A text with one is
    # not used, so it is never the answer the model is trained toward.
    # Tatoeba's sentences are proofread, so a word it uses is a real word.
    misspelled = {wrong for right, wrongs in real.items() for wrong in wrongs
                  if wrong not in real and checked[wrong] < 3 and ordinary[wrong] * MISSPELLING_RATIO < ordinary[right]}

    def plain(word):
        """An ordinary word, not one that is mostly somebody's name ("mark", "rose")."""
        return ordinary[word] >= COMMON and capitalized[word] * NAME_RATIO < ordinary[word]

    # The same for wrong spellings of held-out words: text containing one is dropped, never learned from.
    misspelled |= {wrong for wrong in (tables / "listed-misspellings.txt").read_text().split("\n")
                   if wrong and wrong not in real and checked[wrong] < 3 and ordinary[wrong] < COMMON}
    # Real words one or two letters apart share a form with a letter or two taken out.
    shortened = collections.defaultdict(list)
    for word, count in sorted(ordinary.items()):
        if count >= COMMON and len(word) >= 3 and word.isalpha() and word not in misspelled:
            for form in without_letters(word, 1 if len(word) <= 4 else 2):
                shortened[form].append(word)
    forms = inflections(ordinary)
    stem_of = {form: stem for stem, endings in forms.items() for form in endings.values()}
    stem_of.update({word: "be" for word in ("is", "are", "was", "were", "am", "be", "been")})

    def reworded(right, wrong):
        """"likes" for "liked" or "we" for "we'll" is a different sentence, not a typing mistake."""
        return ordinary[wrong] >= COMMON and (stem_of.get(wrong, wrong) == stem_of.get(right, right)
                                              or wrong.split("'")[0] == right.split("'")[0] != "it")

    # After autocorrect, a quarter of what is still wrong is a real word
    # ("cab" for "can"). Those are the hardest to notice, so favour them.
    real = {right: [(wrong, weight * (REAL_WORD_WEIGHT if ordinary[wrong] >= COMMON and wrong not in misspelled else 1))
                    for wrong, weight in wrongs.items() if not reworded(right, wrong)] for right, wrongs in real.items()}
    real = {right: wrongs for right, wrongs in real.items() if wrongs}
    similar = collections.defaultdict(list)
    for word, count in sorted(ordinary.items()):
        if count >= COMMON and len(word) >= 4 and word.isalpha() and word not in misspelled:
            similar[word[:2]].append(word)
    confusable = {word: [other for other in group.split() if other != word]
                  for group in CONFUSABLES for word in group.split()}
    grammar = (forms, {f["s"]: stem for stem, f in forms.items() if "s" in f},
               {f["ing"]: stem for stem, f in forms.items() if "ing" in f},
               {f["ed"]: stem for stem, f in forms.items() if "ed" in f}, confusable, ordinary, held_words)

    names = (pathlib.Path(__file__).parent / "names.txt").read_text().split()
    written = collections.Counter()
    with open(output, "w") as target:
        for source, group in paragraphs.items():
            texts = []
            for paragraph in group:
                rng = random.Random(hashlib.sha1("\t".join(paragraph).encode()).digest())
                while paragraph:
                    size = pick(rng, SENTENCES_PER_TEXT)
                    texts.append(" ".join(paragraph[:size]))
                    paragraph = paragraph[size:]
            for original in texts:
                if any(match.group().lower() in misspelled for match in TOKEN.finditer(original)):
                    written["skipped for a misspelling in the source"] += 1
                    continue
                for copy in range(COPIES[source]):
                    rng = random.Random(hashlib.sha1(f"{copy}:{original}".encode()).digest())
                    # Tatoeba's people are nearly all called Tom or Mary. Other names take their
                    # place most of the time, so an unfamiliar name is seen as correct text.
                    renamed = {name: rng.choice(names) for name in ("Tom", "Mary")} if rng.random() < RENAMED_SHARE else {}
                    clean = re.sub(r"\b(Tom|Mary)\b", lambda match: renamed.get(match.group(), match.group()), original)
                    matches = list(TOKEN.finditer(clean))
                    ends = [match.end() for match in matches]
                    words = [match.group() for match in matches]
                    gaps = [clean[a:b.start()] for a, b in zip([0] + ends, matches)] + [clean[ends[-1]:]]
                    starts = {at for at in range(len(words)) if at == 0 or gaps[at].strip()[-1:] in tuple(".?!")}
                    errors, edits = [], []
                    if rng.random() >= CLEAN_SHARE:
                        # A short text with several mistakes can't be read by anyone.
                        misspellings = min(pick(rng, MISSPELLINGS_PER_TEXT), max(1, len(words) // WORDS_PER_MISTAKE))
                        others = min(pick(rng, OTHER_MISTAKES_PER_TEXT), max(1, len(words) // WORDS_PER_MISTAKE))
                        free = set(range(len(words)))
                        for _ in range(others):
                            for _ in range(4):  # not every kind is possible in every text
                                kind = pick(rng, OTHER_MISTAKES)
                                if other_mistake(rng, kind, words, gaps, free, grammar):
                                    edits.append(kind)
                                    break
                        surface = []
                        surface_mistakes(rng, words, gaps, starts, surface, plain)
                        if not edits and not surface:
                            misspellings = max(misspellings, 1)
                        # Names and rare words are left alone: nobody can know how
                        # a stranger's name is spelled, and the model shouldn't guess.
                        spans = [at for at in sorted(free) if words[at].lower() not in held_words and len(words[at]) >= 2
                                 and ordinary[matches[at].group().lower()] >= COMMON and words[at] == matches[at].group()
                                 and (matches[at].group()[0].islower() or at == 0 and plain(words[at].lower()))]
                        for at in sorted(rng.sample(spans, min(len(spans), misspellings))):
                            word = words[at]
                            lower = word.lower()
                            roll = rng.random()
                            if lower in real and roll < REAL_SHARE:
                                typed, kind = pick(rng, real[lower]), "real"
                            elif len(lower) >= 5 and roll > 1 - DISASTER_SHARE:
                                typed, kind = disaster(rng, lower, kinds), "disaster"
                            elif len(lower) >= 3 and lower.isalpha() and 1 - DISASTER_SHARE - AUTOCORRECT_SHARE - NEIGHBOUR_SHARE < roll <= 1 - DISASTER_SHARE - AUTOCORRECT_SHARE:
                                near = sorted({w for form in without_letters(lower, 1 if len(lower) <= 4 else 2) for w in shortened.get(form, [])
                                               if w != lower and difflib.SequenceMatcher(None, w, lower).ratio() >= 0.7})
                                typed, kind = (rng.choice(near), "neighbour") if near else (lower, "slips")
                                if kind == "slips":
                                    for _ in range(pick(rng, slip_counts)):
                                        typed = slip(rng, typed, pick(rng, kinds))
                            elif len(lower) >= 4 and roll > 1 - DISASTER_SHARE - AUTOCORRECT_SHARE and similar.get(lower[:2]):
                                near = [w for w in rng.sample(similar[lower[:2]], min(40, len(similar[lower[:2]])))
                                        if w != lower and abs(len(w) - len(lower)) <= 3
                                        and difflib.SequenceMatcher(None, w, lower).ratio() >= 0.5]
                                typed, kind = (near[0], "autocorrect") if near else (lower, "slips")
                            else:
                                typed, kind = lower, "slips"
                                for _ in range(pick(rng, slip_counts)):
                                    typed = slip(rng, typed, pick(rng, kinds))
                            if typed == lower or not typed or kind != "real" and reworded(lower, typed):
                                continue
                            if word[0].isupper() and rng.random() < 0.8:
                                typed = typed[0].upper() + typed[1:]
                            words[at] = typed
                            errors.append([typed, matches[at].group()])
                            written[kind] += 1
                        edits += surface
                    noisy = "".join(gap + word for gap, word in zip(gaps, words)) + gaps[-1]
                    if noisy == clean:  # "its" to "it's" and then no apostrophes
                        edits = []
                    written.update(edits)
                    written[source + (" clean" if noisy == clean else " with mistakes")] += 1
                    target.write(json.dumps({"source": source, "noisy": noisy, "clean": clean,
                                             "errors": errors, "edits": edits}) + "\n")
    for kind, count in sorted(written.items()):
        print(f"{count:>9}  {kind}")


if __name__ == "__main__":
    main()
