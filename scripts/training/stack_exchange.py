#!/usr/bin/env python3
"""Collects clean paragraphs from Stack Exchange posts and comments.

Usage: python3 scripts/training/stack_exchange.py DATA_DIRECTORY

DATA_DIRECTORY/stackexchange/SITE/ holds Posts.xml and Comments.xml from that
site's archive at https://archive.org/download/stackexchange (CC BY-SA 4.0).
Writes DATA_DIRECTORY/stackexchange/paragraphs.txt: one paragraph per line,
its sentences separated by tabs, sites and rows in a fixed order.

Only posts and comments other people voted up are read. Code, quotations,
links and anything that isn't an ordinary sentence are left out.
"""
import hashlib
import html
import pathlib
import re
import sys
import xml.etree.ElementTree as ElementTree

MINIMUM_SCORE = {"Posts.xml": 2, "Comments.xml": 1}
REMOVED = "\x00"
BLOCKS = re.compile(r"<(pre|blockquote)\b.*?</\1>", re.S)
SPANS = re.compile(r"<(code|a|kbd)\b.*?</\1>|<img\b[^>]*>|`[^`]*`|\[[^\]]*\]\([^)]*\)|https?://\S+", re.S)
PARAGRAPH = re.compile(r"<(p|li)\b[^>]*>(.*?)</\1>", re.S)
TAG = re.compile(r"<[^>]+>")
BOUNDARY = re.compile(r"(?<=[.?!])\s+(?=[A-Z])")
ABBREVIATION = re.compile(r"\b(Mr|Mrs|Ms|Dr|Prof|St|vs|etc|e\.g|i\.e|No|Inc|Ltd|Jr|Sr|approx|[A-Z])\.$")
SENTENCE = re.compile(r"[A-Z][A-Za-z0-9 ,.'?!;:()\"%$/-]+[.?!]")
QUOTES = str.maketrans({"‘": "'", "’": "'", "“": '"', "”": '"', " ": " "})


def sentences_of(text):
    pieces, sentences = BOUNDARY.split(" ".join(text.translate(QUOTES).split())), []
    for piece in pieces:
        if sentences and ABBREVIATION.search(sentences[-1]):
            sentences[-1] += " " + piece
        else:
            sentences.append(piece)
    return sentences


def usable(sentence):
    words = sentence.split()
    letters = sum(character.isalpha() for character in sentence)
    return (SENTENCE.fullmatch(sentence) is not None and 4 <= len(words) <= 40
            and letters >= 0.75 * len(sentence.replace(" ", "")) and max(map(len, words)) <= 24
            and sentence.count('"') % 2 == 0 and sentence.count("(") == sentence.count(")"))


def paragraphs_of(name, row):
    if name == "Posts.xml":
        body = SPANS.sub(REMOVED, BLOCKS.sub("", row.get("Body", "")))
        return [html.unescape(TAG.sub("", match.group(2))) for match in PARAGRAPH.finditer(body)]
    return [re.sub(r"^@\S+[,:]?\s+", "", SPANS.sub(REMOVED, row.get("Text", "")))]


def main():
    directory = pathlib.Path(sys.argv[1]) / "stackexchange"
    seen, written = set(), 0
    with open(directory / "paragraphs.txt", "w") as target:
        for site in sorted(path for path in directory.iterdir() if path.is_dir()):
            for name, minimum in MINIMUM_SCORE.items():
                for _, row in ElementTree.iterparse(site / name):
                    if row.tag == "row" and int(row.get("Score", "0")) >= minimum:
                        for paragraph in paragraphs_of(name, row):
                            kept = []
                            for sentence in sentences_of(paragraph):
                                digest = hashlib.sha1(sentence.encode()).digest()[:8]
                                if usable(sentence) and digest not in seen:
                                    seen.add(digest)
                                    kept.append(sentence)
                                elif kept:
                                    # Only neighbouring sentences stay together.
                                    target.write("\t".join(kept) + "\n")
                                    written += len(kept)
                                    kept = []
                            if kept:
                                target.write("\t".join(kept) + "\n")
                                written += len(kept)
                    row.clear()
            print(site.name, written, "sentences so far")


if __name__ == "__main__":
    main()
