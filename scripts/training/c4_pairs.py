#!/usr/bin/env python3
"""Picks small grammar corrections out of the C4_200M collection.

Usage: python3 scripts/training/c4_pairs.py C4_SAMPLE.tsv OUT.jsonl

C4_SAMPLE.tsv is lines of one shard of
https://huggingface.co/datasets/liweili/c4_200m (`data.zip`; web text with
mistakes a model put in, CC BY 4.0): a sentence with mistakes, a tab, the
sentence without. Many of its pairs reword the sentence or change what it
says. Those would teach the keyboard to rewrite, so a pair is kept only
when every difference is small: a word in another form or spelling, one
small grammar word for another, or a small grammar word or punctuation
mark added or dropped. OUT.jsonl has {"noisy", "clean"} lines, the form of
grammar-pairs.jsonl.
"""
import difflib
import json
import pathlib
import re
import sys

FROZEN = pathlib.Path(__file__).parent.parent / "frozen"
SMALL_WORDS = set("""a an the this that these those am is are was were be been being have has had do does did will would
    can could should may might must i me my he him his she her it its we us our they them their you your who whom which
    what in on at to for of with by from about into than then as and or but if so not n't 's 're 've 'm 'll 'd there""".split())
INFORMAL_WORDS = set("""lol lmao rofl omg tbh imo imho idk btw smh fyi asap rn af wtf wth tf ngl irl dm dms pm nvm brb ttyl
    gonna wanna gotta kinda sorta outta dunno ya nah nope yep yup yea yeah ugh meh aww haha hahaha hehe
    dude bro bruh fam homie bestie noob yolo mid cap sus lit vibe vibes salty lowkey highkey flex ghosted
    cuz bc tho thru prolly def defo fav fave prod dev devs repo repos pics pic vid vids info stats specs
    congrats props legit totes hella stoked bummed hyped chill dope sick rad retro mod mods admin admins
    meme memes selfie selfies ok okay pls plz thx ty np gg op oc tldr""".split())
MOST_DIFFERENCES = 3


def held_out():
    words, sentences = set(), set()
    for split in ("held-out", "tuning", "fitting"):
        words_file = FROZEN / f"{split}-words.txt"
        if words_file.exists():
            words.update(line.strip().lower() for line in words_file.read_text().splitlines() if line.strip())
        sentences_file = FROZEN / f"{split}-sentences.txt"
        if sentences_file.exists():
            sentences.update(line.strip().lower() for line in sentences_file.read_text().splitlines() if line.strip())
    return words, sentences


def split_words(text):
    text = text.replace("’", "'")
    text = re.sub(r"(?i)([a-z])(n't)\b", r"\1 \2", text)
    text = re.sub(r"(?i)([a-z])('(?:s|m|re|ve|ll|d))\b", r"\1 \2", text)
    return re.findall(r"[A-Za-z0-9']+|[^\sA-Za-z0-9']", text)


def small(before, after):
    """Whether one stretch of difference is a correction of form and not a rewording."""
    if len(before) > 2 or len(after) > 2:
        return False
    if len(before) == len(after):
        return all(typed.lower() == meant.lower() or {typed.lower(), meant.lower()} <= SMALL_WORDS
                   or typed.isalpha() and meant.isalpha()
                   and difflib.SequenceMatcher(None, typed.lower(), meant.lower(), autojunk=False).ratio() >= 0.6
                   for typed, meant in zip(before, after))
    # A word or mark added or dropped, beside words that stay as they are.
    longer, shorter = (before, after) if len(before) > len(after) else (after, before)
    extra = [word for word in longer if word not in shorter]
    return len(longer) - len(shorter) == 1 and len(extra) == 1 and (extra[0].lower() in SMALL_WORDS or not extra[0].isalnum())


def main():
    kept = seen = 0
    held_words, held_sentences = held_out()
    with open(sys.argv[1], encoding="utf-8", errors="replace") as source, open(sys.argv[2], "w") as out:
        for line in source:
            seen += 1
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 2:
                continue
            noisy, clean = parts
            if noisy == clean or not clean.isascii() or not noisy.isascii() or "http" in clean or "@" in clean:
                continue
            if not clean[:1].isupper() or clean[-1:] not in ".?!":
                continue
            if clean.strip().lower() in held_sentences or noisy.strip().lower() in held_sentences:
                continue
            noisy_words = set(re.findall(r"[a-z]+", noisy.lower()))
            clean_words = set(re.findall(r"[a-z]+", clean.lower()))
            if (noisy_words - clean_words) & INFORMAL_WORDS:
                continue
            if (clean_words - noisy_words) & held_words:
                continue
            typed, meant = split_words(noisy), split_words(clean)
            if not 5 <= len(meant) <= 40:
                continue
            changes = [(typed[i1:i2], meant[j1:j2]) for operation, i1, i2, j1, j2
                       in difflib.SequenceMatcher(None, typed, meant, autojunk=False).get_opcodes() if operation != "equal"]
            if len(changes) <= MOST_DIFFERENCES and all(small(before, after) for before, after in changes):
                out.write(json.dumps({"noisy": noisy, "clean": clean}) + "\n")
                kept += 1
    print(f"kept {kept:,} of {seen:,} pairs")


if __name__ == "__main__":
    main()
