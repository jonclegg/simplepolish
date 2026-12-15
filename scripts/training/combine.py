#!/usr/bin/env python3
"""Combines the trained model with Apple's spell checker and scores the result.

Usage:
  python3 scripts/training/combine.py features WORK WEIGHTS CASES.json APPLE.json FEATURES.pickle LEXICON.tsv
  python3 scripts/training/combine.py tune FEATURES.pickle SETTINGS.json
  python3 scripts/training/combine.py score FEATURES.pickle SETTINGS.json OUTPUTS.json

APPLE.json lists, for each case, the words Apple's checker flags and its
guesses for each. "features" runs the model once over every case and saves
what a decision needs. LEXICON.tsv is the keyboard's word list: a word and
how common it is (Zipf scale, about 1 to 7) on each line. "tune" searches for settings on the tuning set.
"score" applies settings and writes outputs for scripts/frozen/score.py.
Tune on spelling-tuning.json only; spelling-frozen.json is only scored.

A word is looked at when the model tags it $SPELL or Apple flags it. Its
candidates are Apple's guesses and the model's likeliest words. Each gets
  the model's score for it in this sentence
  + LIKENESS x how alike it and the typed word are
  + FIRST_GUESS if it is Apple's first guess, or OTHER_GUESS if a later one
and the best candidate replaces the typed word if it beats a bar that
depends on who flagged the word: both, the model only, or Apple only.
"""
import difflib
import json
import math
import pathlib
import pickle
import random
import re
import sys

MODEL_CANDIDATES = 100
TRIED_IN_PLACE = 16
SETTINGS = {"likeness": 10.0, "first_guess": 3.0, "other_guess": 1.0, "long_word": -6.0,
            "bar_both": -5.0, "bar_model": -2.0, "bar_apple": -2.0, "bar_neither": 20.0,
            "spell_tag": 0.0, "error_flag": 0.0, "typed_word": 0.0, "typed_long_word": -12.0,
            "typed_is_a_word": 0.0, "typed_how_common": 0.0, "candidate_how_common": 0.0, "candidate_not_a_word": 0.0}
LOOK_AT = 0.03  # also look at words the model gives at least this chance of being misspelled
CLEAN_KEPT = 0.979  # what v6 keeps unchanged; settings that keep less are not considered


# Contractions typed without their apostrophe, where the bare spelling is not itself a common word.
# The app's rules already repair these before the model runs ("ill", "were", "its" and "hes" need the sentence).
APOSTROPHES = {"cant": "can't", "dont": "don't", "doesnt": "doesn't", "didnt": "didn't", "isnt": "isn't", "wasnt": "wasn't",
               "arent": "aren't", "werent": "weren't", "wouldnt": "wouldn't", "couldnt": "couldn't", "shouldnt": "shouldn't",
               "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't", "im": "I'm", "ive": "I've", "youre": "you're",
               "youve": "you've", "youll": "you'll", "theyre": "they're", "theyve": "they've", "thats": "that's",
               "whats": "what's", "theres": "there's", "heres": "here's", "wont": "won't", "aint": "ain't", "weve": "we've"}


# Words the app's confusion stage decides, because the right answer may be a contraction ("your" to "you're").
LEFT_TO_CONFUSION_STAGE = {"their", "there", "your", "its", "were", "whose"}
CALENDAR = {"monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
            "april", "may", "june", "july", "august", "september", "october", "november", "december"}


def with_apostrophes(text):
    def repaired(match):
        fixed = APOSTROPHES[match.group().lower()]
        return fixed[0].upper() + fixed[1:] if match.group()[0].isupper() else fixed
    return re.sub(r"\b(?:" + "|".join(APOSTROPHES) + r")\b", repaired, text, flags=re.IGNORECASE)


def likeness(typed, word):
    return difflib.SequenceMatcher(None, typed.lower(), word.lower(), autojunk=False).ratio()


def without_letters(word, most):
    """The word with up to `most` letters taken out, every way."""
    found, edge = {word}, {word}
    for _ in range(most):
        edge = {text[:at] + text[at + 1:] for text in edge for at in range(len(text))}
        found |= edge
    return found


def features(work, weights, cases_path, apple_path, output, lexicon_path):
    import torch
    sys.path.insert(0, str(pathlib.Path(work) / "gector-repo" / "src"))
    sys.path.insert(0, str(pathlib.Path(__file__).parent))
    import train
    from gector.predict import edit_src_by_tags, load_verb_dict
    from transformers import AutoConfig, AutoTokenizer
    verb_forms, verb_decode = load_verb_dict(str(pathlib.Path(work) / "verb-form-vocab.txt"))
    tokenizer = AutoTokenizer.from_pretrained(train.TAGGER, add_prefix_space=True)
    labels = dict(AutoConfig.from_pretrained(train.TAGGER).label2id)
    labels[train.SPELL] = len(labels)
    names = {index: name for name, index in labels.items()}
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    model = train.build_model("gector", tokenizer, len(labels))
    model.load_state_dict(torch.load(weights, map_location="cpu"))
    model = model.to(device).eval()
    common = {line.split("\t")[0]: float(line.split("\t")[1]) for line in pathlib.Path(lexicon_path).read_text().splitlines()}
    # Words of the list that are within two letter changes of a typed word share a shortened form with it.
    shortened = {}
    for known in common:
        if known.isalpha() and len(known) >= 2:
            for form in without_letters(known, 1 if len(known) <= 4 else 2):
                shortened.setdefault(form, []).append(known)
    cases, apple = json.loads(pathlib.Path(cases_path).read_text()), json.loads(pathlib.Path(apple_path).read_text())
    rows = []
    with torch.no_grad():
        for start in range(0, len(cases), 64):
            group = [["$START"] + train.split_words(with_apostrophes(case["input"])) for case in cases[start:start + 64]]
            encoded = tokenizer(group, is_split_into_words=True, truncation=True, max_length=train.MAXIMUM_PIECES,
                                padding=True, return_tensors="pt").to(device)
            hidden = model.encode(encoded["input_ids"], encoded["attention_mask"])
            tag_chances = torch.log_softmax(model.label_proj_layer(hidden).float(), -1).cpu()
            tag_choice = tag_chances.argmax(-1)
            error_chances = torch.log_softmax(model.d_proj_layer(hidden).float(), -1)[..., 1].cpu()
            for row, words in enumerate(group):
                guesses = {word: found for word, found in apple[start + row]}
                # Apple may flag one part of a hyphenated word; the model sees the whole of it.
                for whole in words:
                    for part in whole.split("-") if "-" in whole else []:
                        if part in guesses and whole not in guesses:
                            guesses[whole] = [whole.replace(part, guess, 1) for guess in guesses[part] if " " not in guess]
                tags, looked_at, previous = [], {}, None
                for position, word in enumerate(encoded.word_ids(row)):
                    if word is None or word == previous:
                        continue
                    previous = word
                    tag = names[int(tag_choice[row, position])]
                    typed = words[word]
                    spell_chance = float(tag_chances[row, position, labels[train.SPELL]])
                    # A capitalized word inside a sentence is probably a name: Apple's flag alone is no reason
                    # to look at it, unless Apple reads it as a weekday or month.
                    starts_sentence = word <= 1 or words[word - 1][-1:] in ".?!\"“:-"
                    if typed in guesses and typed[:1].isupper() and not starts_sentence \
                            and not any(guess.lower() in CALENDAR for guess in guesses[typed]):
                        del guesses[typed]
                    if typed.lower() in LEFT_TO_CONFUSION_STAGE:
                        tags.append("$KEEP" if tag == train.SPELL else tag)
                        continue
                    if tag == train.SPELL or typed in guesses or (spell_chance > math.log(LOOK_AT) and typed.isalpha()):
                        scores = torch.log_softmax(model.words(hidden[row, position]).float(), -1).cpu()
                        best = scores.topk(MODEL_CANDIDATES)
                        candidates = {}
                        for piece, score in zip(best.indices.tolist(), best.values.tolist()):
                            text = tokenizer.decode([piece])
                            if text.startswith(" ") and text.strip().isalpha():
                                candidates[text.strip()] = {"score": score, "model": True}
                        for rank, guess in enumerate(guesses.get(typed, [])):
                            pieces = tokenizer.encode(" " + guess, add_special_tokens=False)
                            entry = candidates.setdefault(guess, {"score": float(scores[pieces[0]]) if len(pieces) == 1 else None})
                            entry["apple"] = rank
                        lower = typed.lower()
                        if lower.isalpha() and len(lower) <= 20:
                            near = {known for form in without_letters(lower, 1 if len(lower) <= 4 else 2) for known in shortened.get(form, [])}
                            for known in sorted(near - {lower}):  # a fixed order, so every run and the app agree
                                if known not in candidates and likeness(lower, known) >= 0.6:
                                    pieces = tokenizer.encode(" " + known, add_special_tokens=False)
                                    candidates[known] = {"score": float(scores[pieces[0]]) if len(pieces) == 1 else None, "near": True}
                        # How well each candidate fits the sentence with the typed word blanked out.
                        # This also scores words longer than one vocabulary piece.
                        span = [at for at, owner in enumerate(encoded.word_ids(row)) if owner == word]
                        ids = encoded["input_ids"][row][encoded["attention_mask"][row].bool()].tolist()
                        by_length = {}
                        for candidate in list(candidates) + [typed]:
                            pieces = tokenizer.encode(" " + candidate, add_special_tokens=False)
                            if len(pieces) <= 6:
                                by_length.setdefault(len(pieces), []).append((candidate, pieces))
                        blank_of = {}
                        for length, same_length in by_length.items():
                            blanked = ids[:span[0]] + [tokenizer.mask_token_id] * length + ids[span[-1] + 1:]
                            filled = model.words(model.encode(torch.tensor([blanked], device=device),
                                                              torch.ones(1, len(blanked), dtype=torch.long, device=device))[0, span[0]:span[0] + length])
                            chances = torch.log_softmax(filled.float(), -1).cpu()
                            for candidate, pieces in same_length:
                                blank_of[candidate] = (sum(float(chances[at, piece]) for at, piece in enumerate(pieces)) / length, length)
                        for candidate, entry in candidates.items():
                            entry["likeness"] = likeness(typed, candidate)
                            entry["common"] = common.get(candidate.lower())
                            entry["blank"] = blank_of.get(candidate)
                        # Put the likeliest candidates into the sentence and ask the model whether
                        # the word, and the sentence around it, now look right.
                        ordered = sorted(candidates, key=lambda c: -(candidates[c]["score"] if candidates[c]["score"] is not None else -99))
                        tried = [c for c in candidates if "apple" in candidates[c]] + ordered[:8] + \
                            sorted((c for c in candidates if candidates[c].get("near")), key=lambda c: -candidates[c]["likeness"])[:6]
                        tried = [c for c in dict.fromkeys(tried) if c != typed][:TRIED_IN_PLACE]
                        if tried:
                            swapped = [words[:word] + [c[0].upper() + c[1:] if typed[:1].isupper() and c[:1].islower() else c] + words[word + 1:] for c in tried]
                            again = tokenizer(swapped, is_split_into_words=True, truncation=True, max_length=train.MAXIMUM_PIECES,
                                              padding=True, return_tensors="pt").to(device)
                            hidden_again = model.encode(again["input_ids"], again["attention_mask"])
                            tags_again = torch.log_softmax(model.label_proj_layer(hidden_again).float(), -1).cpu()
                            errors_again = torch.log_softmax(model.d_proj_layer(hidden_again).float(), -1).cpu()
                            for number, candidate in enumerate(tried):
                                owners = again.word_ids(number)
                                firsts = [at for at, owner in enumerate(owners) if owner is not None and (at == 0 or owners[at - 1] != owner)]
                                here = next(at for at in firsts if owners[at] == word)
                                others = [at for at in firsts if owners[at] != word]
                                candidates[candidate]["in_place"] = (
                                    float(tags_again[number, here, labels["$KEEP"]]), float(errors_again[number, here, 0]),
                                    float(errors_again[number, others, 0].sum()) if others else 0.0)
                        firsts = [at for at, owner in enumerate(encoded.word_ids(row)) if owner is not None and (at == 0 or encoded.word_ids(row)[at - 1] != owner)]
                        rest = [at for at in firsts if encoded.word_ids(row)[at] != word]
                        rest_now = float(torch.log_softmax(model.d_proj_layer(hidden[row, rest]).float(), -1)[:, 0].sum()) if rest else 0.0
                        own = tokenizer.encode(" " + typed, add_special_tokens=False)
                        looked_at[len(tags)] = {"typed": typed, "model": tag == train.SPELL, "apple": typed in guesses,
                                                "candidates": candidates, "spell_tag": spell_chance,
                                                "error_flag": float(error_chances[row, position]),
                                                "common": common.get(typed.lower()), "blank": blank_of.get(typed),
                                                "keep_tag": float(tag_chances[row, position, labels["$KEEP"]]), "rest": rest_now,
                                                "typed_word": float(scores[own[0]]) if len(own) == 1 else None}
                        if tag == train.SPELL:
                            tag = "$KEEP"
                    tags.append(tag)
                # The model's other edits (grammar, capitals, punctuation) are applied as it gave them.
                rows.append({"words": words, "tags": tags, "looked_at": looked_at})
    for row in rows:
        row["edited"] = None
    pickle.dump({"cases": cases, "rows": rows, "work": str(work)}, open(output, "wb"))
    print(len(rows), "cases,", sum(len(row["looked_at"]) for row in rows), "words looked at")


def decide(word, settings):
    """The replacement for a flagged word, or None to leave it."""
    best, best_score = None, None
    for candidate, entry in word["candidates"].items():
        if candidate.lower() == word["typed"].lower():  # a change of capitals only is not a spelling fix
            continue
        score = entry["score"] if entry["score"] is not None else settings["long_word"]
        score += settings["likeness"] * entry["likeness"]
        if "apple" in entry:
            score += settings["first_guess"] if entry["apple"] == 0 else settings["other_guess"]
        score += settings["candidate_how_common"] * entry["common"] if entry["common"] is not None else settings["candidate_not_a_word"]
        if best_score is None or score > best_score:
            best, best_score = candidate, score
    if best is None:
        return None
    # How sure the model is that the word is wrong, and how well the typed word itself fits.
    typed = word["typed_word"] if word["typed_word"] is not None else settings["typed_long_word"]
    if word["common"] is not None:  # a real word is changed less readily, a common one less still
        best_score -= settings["typed_is_a_word"] + settings["typed_how_common"] * word["common"]
    best_score += settings["spell_tag"] * word["spell_tag"] + settings["error_flag"] * word["error_flag"] - settings["typed_word"] * typed
    bar = settings["bar_both"] if word["model"] and word["apple"] else settings["bar_model"] if word["model"] else \
        settings["bar_apple"] if word["apple"] else settings["bar_neither"]
    return best if best_score >= bar else None


def simple_words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'"))


def outputs_for(data, settings, apply_tags=None):
    """Corrected words for every case. Without apply_tags only the spelling choices are applied."""
    results = []
    for row in data["rows"]:
        words, tags = list(row["words"]), list(row["tags"])
        for at, word in row["looked_at"].items():
            chosen = decide(word, settings)
            if chosen:
                if word["typed"][:1].isupper() and chosen[:1].islower():
                    chosen = chosen[0].upper() + chosen[1:]
                words[at], tags[at] = chosen, "$KEEP"  # the model's own edit for this word is dropped
        if apply_tags:
            words = [word for word in apply_tags([words], [tags])[0] if word]
        results.append(words[1:])
    return results


def rates(data, settings, apply_tags=None):
    fixed, kept = {}, {}
    for case, words in zip(data["cases"], outputs_for(data, settings, apply_tags)):
        joined = re.sub(r" (n't|'(?:s|m|re|ve|ll|d))\b", r"\1", " ".join(words), flags=re.IGNORECASE)  # "do n't" is "don't"
        written, wanted = simple_words(joined), simple_words(case["expected"])
        group = fixed if case.get("errors") else kept
        total = group.setdefault(case["group"], [0, 0])
        total[0] += written == wanted
        total[1] += 1
    return ({name: right / count for name, (right, count) in fixed.items()},
            {name: right / count for name, (right, count) in kept.items()})


def tagger(data):
    sys.path.insert(0, str(pathlib.Path(data["work"]) / "gector-repo" / "src"))
    from gector.predict import edit_src_by_tags, load_verb_dict
    verb_forms, verb_decode = load_verb_dict(str(pathlib.Path(data["work"]) / "verb-form-vocab.txt"))
    return lambda words, tags: edit_src_by_tags(words, tags, verb_forms, verb_decode)


def tune(features_path, settings_path, TRIALS=400):
    data = pickle.load(open(features_path, "rb"))
    apply_tags = tagger(data)
    rng = random.Random(1)

    def value(settings):
        fixed, kept = rates(data, settings, apply_tags)
        return (sum(fixed.values()) / len(fixed) if min(kept.values()) >= CLEAN_KEPT else min(kept.values()) - 1), fixed, kept

    start = dict(SETTINGS)
    if pathlib.Path(settings_path).exists():  # carry on from earlier settings
        start.update(json.loads(pathlib.Path(settings_path).read_text()))
    best, (best_value, fixed, kept) = start, value(start)
    print("start", round(best_value, 4), {k: round(v, 3) for k, v in {**fixed, **kept}.items()}, flush=True)
    for trial in range(int(TRIALS)):
        moved = rng.sample(sorted(best), rng.choice([1, 1, 2, 3]))  # a few settings at a time
        tried = {name: amount + (rng.gauss(0, rng.choice([0.3, 1.0, 3.0])) if name in moved else 0) for name, amount in best.items()}
        tried_value, tried_fixed, tried_kept = value(tried)
        if tried_value > best_value:
            best, best_value, fixed, kept = tried, tried_value, tried_fixed, tried_kept
            print(trial, round(best_value, 4), {k: round(v, 3) for k, v in {**fixed, **kept}.items()}, flush=True)
    pathlib.Path(settings_path).write_text(json.dumps({name: round(amount, 3) for name, amount in best.items()}, indent=1) + "\n")


def score(features_path, settings_path, outputs_path):
    sys.path.insert(0, str(pathlib.Path(__file__).parent))
    import train
    data = pickle.load(open(features_path, "rb"))
    settings = json.loads(pathlib.Path(settings_path).read_text())
    texts = [train.join_words(words) for words in outputs_for(data, settings, tagger(data))]
    pathlib.Path(outputs_path).write_text(json.dumps(texts))


if __name__ == "__main__":
    {"features": features, "tune": tune, "score": score}[sys.argv[1]](*sys.argv[2:])
