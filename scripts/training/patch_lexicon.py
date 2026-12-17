#!/usr/bin/env python3
"""Adds missing standard modern English words to a bundle's lexicon.tsv.

Usage: python3 scripts/training/patch_lexicon.py INPUT_LEXICON.tsv OUTPUT_LEXICON.tsv
"""
import sys

ADDITIONS = [
    ("resend", 3.8, 1),
    ("resending", 3.4, 1),
    ("resends", 3.2, 1),
    ("reword", 3.4, 1),
    ("reworded", 3.2, 1),
    ("rewording", 3.3, 1),
    ("resubmit", 3.5, 1),
    ("resubmitted", 3.3, 1),
    ("resubmitting", 3.2, 1),
    ("reattach", 3.3, 1),
    ("reattached", 3.3, 1),
    ("reupload", 3.3, 1),
    ("reuploaded", 3.2, 1),
    ("unmute", 3.5, 1),
    ("unmuted", 3.3, 1),
    ("unfollow", 3.7, 1),
    ("unfollowed", 3.5, 1),
    ("onboarding", 3.9, 1),
    ("offboarding", 3.2, 1),
    ("paywall", 3.8, 1),
    ("paywalls", 3.4, 1),
    ("waitlist", 3.8, 1),
    ("waitlisted", 3.4, 1),
    ("wishlist", 3.9, 1),
    ("autofill", 3.5, 1),
    ("autosave", 3.5, 1),
    ("markdown", 3.8, 1),
    ("plaintext", 3.4, 1),
    ("livestream", 3.8, 1),
    ("livestreamed", 3.3, 1),
    ("retrain", 3.6, 1),
    ("retrained", 3.4, 1),
    ("retraining", 3.6, 1),
    ("backfill", 3.4, 1),
    ("backfilled", 3.1, 1),
    ("worktree", 3.1, 1),
    ("worktrees", 3.0, 1),
    ("monorepo", 3.3, 1),
    ("microsecond", 3.5, 1),
    ("microseconds", 3.5, 1),
    ("nanosecond", 3.5, 1),
    ("nanoseconds", 3.5, 1),
    ("yellowed", 3.3, 1),
    ("incompletes", 3.0, 1),
    ("transformism", 2.8, 0),
    ("elevenish", 3.0, 0),
    ("downvote", 3.7, 1),
    ("downvoted", 3.6, 1),
    ("upvote", 3.8, 1),
    ("upvoted", 3.6, 1),
    ("multitasking", 3.9, 1),
    ("screengrab", 3.4, 1),
    ("timelapse", 3.5, 1),
    ("crowdfund", 3.3, 1),
    ("crowdfunded", 3.4, 1),
]


def main():
    if len(sys.argv) != 3:
        sys.exit("Usage: patch_lexicon.py INPUT_LEXICON.tsv OUTPUT_LEXICON.tsv")
    input_path, output_path = sys.argv[1], sys.argv[2]
    existing = {}
    lines = []
    with open(input_path, encoding="utf-8") as handle:
        for line in handle:
            stripped = line.rstrip("\n")
            if not stripped:
                continue
            word = stripped.split("\t", 1)[0]
            existing[word] = True
            lines.append(stripped)
    added = 0
    for word, zipf, is_candidate in ADDITIONS:
        if word in existing:
            continue
        lines.append(f"{word}\t{zipf:.2f}\t{is_candidate}")
        added += 1
    with open(output_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    print(f"Wrote {len(lines):,} entries to {output_path} (+{added} added)")


if __name__ == "__main__":
    main()
