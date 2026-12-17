#!/usr/bin/env python3
"""Picks small grammar corrections out of the C4_200M collection.

Usage:
  python3 scripts/training/c4_pairs.py C4_SAMPLE.tsv OUT.jsonl
  python3 scripts/training/c4_pairs.py --zip data.zip OUT.jsonl [--max-lines 30000000] [--workers 12]

C4_SAMPLE.tsv (or TSV shards inside data.zip) comes from
https://huggingface.co/datasets/liweili/c4_200m (`data.zip`; web text with
mistakes a model put in, CC BY 4.0): a sentence with mistakes, a tab, the
sentence without. Many of its pairs reword the sentence or change what it
says. Those would teach the keyboard to rewrite, so a pair is kept only
when every difference is small: a word in another form or spelling, one
small grammar word for another, or a small grammar word or punctuation
mark added or dropped. OUT.jsonl has {"noisy", "clean"} lines, the form of
grammar-pairs.jsonl.
"""
import argparse
import concurrent.futures
import difflib
import io
import json
import pathlib
import re
import zipfile

from huggingface_hub import hf_hub_download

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

_HELD_WORDS = set()
_HELD_SENTENCES = set()


def held_out():
    words, sentences = set(), set()
    for split in ("held-out", "tuning", "fitting"):
        words_file = FROZEN / f"{split}-words.txt"
        assert words_file.exists(), f"missing frozen held-out word list: {words_file}"
        words.update(line.strip().lower() for line in words_file.read_text().splitlines() if line.strip())
        sentences_file = FROZEN / f"{split}-sentences.txt"
        assert sentences_file.exists(), f"missing frozen held-out sentence list: {sentences_file}"
        sentences.update(line.strip().lower() for line in sentences_file.read_text().splitlines() if line.strip())
    assert words and sentences, "frozen held-out word/sentence lists must be non-empty"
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


def filter_line(line, held_words, held_sentences):
    parts = line.rstrip("\r\n").split("\t")
    if len(parts) != 2:
        return None
    noisy, clean = parts
    if noisy == clean or not clean.isascii() or not noisy.isascii() or "http" in clean or "@" in clean:
        return None
    if not clean[:1].isupper() or clean[-1:] not in ".?!":
        return None
    if clean.strip().lower() in held_sentences or noisy.strip().lower() in held_sentences:
        return None
    noisy_words = set(re.findall(r"[a-z]+", noisy.lower()))
    clean_words = set(re.findall(r"[a-z]+", clean.lower()))
    if (noisy_words - clean_words) & INFORMAL_WORDS:
        return None
    if (clean_words - noisy_words) & held_words:
        return None
    typed, meant = split_words(noisy), split_words(clean)
    if not 5 <= len(meant) <= 40:
        return None
    changes = [(typed[i1:i2], meant[j1:j2]) for operation, i1, i2, j1, j2
               in difflib.SequenceMatcher(None, typed, meant, autojunk=False).get_opcodes() if operation != "equal"]
    if len(changes) <= MOST_DIFFERENCES and all(small(before, after) for before, after in changes):
        return json.dumps({"noisy": noisy, "clean": clean})
    return None


def _init_worker(held_words, held_sentences):
    global _HELD_WORDS, _HELD_SENTENCES
    _HELD_WORDS, _HELD_SENTENCES = held_words, held_sentences


def _process_chunk(lines):
    results = []
    for line in lines:
        item = filter_line(line, _HELD_WORDS, _HELD_SENTENCES)
        if item is not None:
            results.append(item)
    return results


def iter_lines(source_path, is_zip, max_lines):
    seen = 0
    if is_zip:
        with zipfile.ZipFile(source_path) as archive:
            members = sorted(name for name in archive.namelist() if ".tsv" in name and not name.endswith("/"))
            assert members, f"no .tsv entries found in zip archive {source_path}"
            for member in members:
                with archive.open(member) as raw:
                    for line in io.TextIOWrapper(raw, encoding="utf-8", errors="replace"):
                        yield line.replace("\0", " ")
                        seen += 1
                        if max_lines and seen >= max_lines:
                            return
    else:
        with open(source_path, encoding="utf-8", errors="replace") as source:
            for line in source:
                yield line.replace("\0", " ")
                seen += 1
                if max_lines and seen >= max_lines:
                    return


def iter_chunks(lines, size=20_000):
    chunk = []
    for line in lines:
        chunk.append(line)
        if len(chunk) >= size:
            yield chunk
            chunk = []
    if chunk:
        yield chunk


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", help="TSV file, data.zip when --zip is set, or hf://liweili/c4_200m")
    parser.add_argument("output", help="output JSONL path")
    parser.add_argument("--zip", action="store_true", help="read TSV shards directly from a zip archive")
    parser.add_argument("--max-lines", type=int, default=0, help="stop after reading this many input lines (0 = all)")
    parser.add_argument("--workers", type=int, default=1, help="worker processes for filtering")
    arguments = parser.parse_args()

    source_path = arguments.source
    is_zip = arguments.zip
    if source_path == "hf://liweili/c4_200m":
        source_path = hf_hub_download("liweili/c4_200m", "data.zip", repo_type="dataset")
        is_zip = True

    held_words, held_sentences = held_out()
    kept = seen = 0
    with open(arguments.output, "w") as out:
        if arguments.workers <= 1:
            for line in iter_lines(source_path, is_zip, arguments.max_lines):
                seen += 1
                item = filter_line(line, held_words, held_sentences)
                if item is not None:
                    out.write(item + "\n")
                    kept += 1
        else:
            with concurrent.futures.ProcessPoolExecutor(
                max_workers=arguments.workers,
                initializer=_init_worker,
                initargs=(held_words, held_sentences),
            ) as pool:
                pending = []
                for chunk in iter_chunks(iter_lines(source_path, is_zip, arguments.max_lines)):
                    seen += len(chunk)
                    pending.append(pool.submit(_process_chunk, chunk))
                    if len(pending) >= arguments.workers * 2:
                        for item in pending.pop(0).result():
                            out.write(item + "\n")
                            kept += 1
                for future in pending:
                    for item in future.result():
                        out.write(item + "\n")
                        kept += 1
    print(f"kept {kept:,} of {seen:,} pairs", flush=True)


if __name__ == "__main__":
    main()
