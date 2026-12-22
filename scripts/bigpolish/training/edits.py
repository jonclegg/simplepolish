#!/usr/bin/env python3
"""Collects real corrections from Stack Exchange's edit histories (CC BY-SA 4.0).

Usage: python3 edits.py ARCHIVES_DIRECTORY OUTPUT_DIRECTORY

ARCHIVES_DIRECTORY/SITE/PostHistory.xml comes from that site's archive at
https://archive.org/download/stackexchange. Where someone other than the
writer edited a post, each changed paragraph gives a pair: what was written,
and the edited text. Edits that add or remove information are left out.

Posts are divided by number, so no post is in two files: one in 20 goes to
final-edits.jsonl, one in 20 to tuning-edits.jsonl and the rest to edits.jsonl.
"""
import collections
import concurrent.futures
import difflib
import hashlib
import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ElementTree

BODY_VERSIONS = {"2", "5"}
MARKDOWN = re.compile(r"[`<>\[\]|*_#\\~^{}]|https?://|www\.|^\s*(\d+[.)]|[-+])\s|^    |&[a-z]+;", re.M)
META = re.compile(r"\b(edit(ed)?|update|thanks|thank you|EDIT|TL;?DR|question|asked|answer|OP|downvot\w+|upvot\w+)\b", re.I)
QUOTES = str.maketrans({"‘": "'", "’": "'", "“": '"', "”": '"', "\u00a0": " "})


def words(text):
    return re.findall(r"[a-z0-9]+(?:'[a-z]+)?", text.lower())


def paragraphs(body):
    texts = [" ".join(part.translate(QUOTES).split()) for part in re.split(r"\n\s*\n", body.replace("\r", "")) if not MARKDOWN.search(part)]
    return [text for text in texts if 20 <= len(text) <= 600]


def is_correction(before, after):
    """Whether an edit fixed the wording and kept the information."""
    old, new = words(before), words(after)
    if old == new or not 5 <= len(old) <= 110 or META.search(before) or META.search(after):
        return False
    if re.findall(r"\d+", before) != re.findall(r"\d+", after) or after[-1] not in ".?!":
        return False
    if not 0.8 <= len(new) / len(old) <= 1.2:
        return False
    return difflib.SequenceMatcher(None, old, new, autojunk=False).ratio() >= 0.7


def pairs_of(versions):
    """Pairs from one post's versions, each (writer, body), oldest first."""
    author = versions[0][0]
    for (_, before), (editor, after) in zip(versions, versions[1:]):
        if editor == author or editor is None:
            continue
        old, new = paragraphs(before), paragraphs(after)
        gone, added = [text for text in old if text not in new], [text for text in new if text not in old]
        for text in gone:
            for match in difflib.get_close_matches(text, added, n=1, cutoff=0.7):
                if is_correction(text, match):
                    yield text, match


def read_site(path):
    posts = collections.defaultdict(list)
    for _, row in ElementTree.iterparse(path):
        if row.tag == "row" and row.get("PostHistoryTypeId") in BODY_VERSIONS:
            posts[int(row.get("PostId"))].append((row.get("UserId"), row.get("Text", "")))
        row.clear()
    found = []
    for post, versions in posts.items():
        for noisy, clean in pairs_of(versions):
            found.append({"site": path.parent.name, "post": post, "noisy": noisy, "clean": clean})
    return found


def main():
    archives, output = map(pathlib.Path, sys.argv[1:3])
    with concurrent.futures.ProcessPoolExecutor() as pool:
        found = [pair for site in pool.map(read_site, sorted(archives.glob("*/PostHistory.xml"))) for pair in site]
    output.mkdir(parents=True, exist_ok=True)
    parts = collections.defaultdict(list)
    for pair in found:
        place = int(hashlib.sha256(f"{pair['site']}/{pair['post']}".encode()).hexdigest(), 16) % 20
        parts[{0: "final-edits", 1: "tuning-edits"}.get(place, "edits")].append(pair)
    for name, pairs in parts.items():
        with open(output / f"{name}.jsonl", "w", encoding="utf-8") as file:
            file.writelines(json.dumps(pair, ensure_ascii=False) + "\n" for pair in pairs)
        print(name, len(pairs), dict(collections.Counter(pair["site"] for pair in pairs)))


if __name__ == "__main__":
    main()
