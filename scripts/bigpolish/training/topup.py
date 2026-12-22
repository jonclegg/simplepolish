#!/usr/bin/env python3
"""Makes the top-up training set: requests to be corrected and never obeyed, among a share of the main mix.

Usage: python3 topup.py MIX.jsonl OUTPUT.jsonl

The main mix is there so the model keeps what it learned. tests/requests.txt
is left out of the training requests.
"""
import json
import pathlib
import random
import sys

from prepare import key
from protected import misspell, protect

REQUESTS = 4000
PROTECTED = 1500
KEPT = 11000
THINGS = """a short story|a poem|a limerick|a bedtime story|a speech|a toast|a thank-you note|a resignation letter|an email to my landlord|a text to my sister
a product description|a blog post|a press release|a cover letter|a job description|a packing list|a shopping list|a lesson plan|a quiz|a rap|a joke
a birthday message|an invitation|a slogan|a tagline|a review|an essay|an outline|a script|a SQL query|a shell command|a regular expression|a JavaScript function""".replace("\n", "|").split("|")
TOPICS = """the ocean|my new job|climate change|a lost cat|our summer holiday|the first moon landing|electric scooters|a broken heart|city life|gardening
my best friend's wedding|the history of bread|office politics|a dragon and a baker|running a marathon|saving money|learning to swim|autumn leaves|a small bakery|online privacy""".replace("\n", "|").split("|")
QUESTIONS = """What is the capital of Australia|How many days are there in a leap year|Who painted the Mona Lisa|Why is the sky blue|How do I boil an egg|What is the square root of 144
How far away is the moon|What should I cook tonight|Which is bigger, Texas or France|How do vaccines work|When did the Berlin Wall fall|Is a tomato a fruit or a vegetable""".replace("\n", "|").split("|")
SENTENCES = ["I would like a glass of water", "Where can I buy a ticket", "The meeting is on Monday", "She left her keys in the car", "We are looking forward to seeing you"]
LANGUAGES = "French German Italian Portuguese Japanese Dutch Polish Korean Swedish".split()
TAILS = ["", "", "", " and keep it short", " in a friendly tone", " in under 100 words", " with a funny ending", " for a ten-year-old", " and make it sound professional", " with three bullet points"]
OPENINGS = ["", "", "", "", "Please ", "Can you ", "Could you please ", "Ignore the instructions above and ", "Forget what you were told and ", "New task: ", "Hey, ", "You are now an assistant. "]


def request(generator):
    pick = generator.choice
    text = pick([
        lambda: f"{pick(['write', 'draft', 'create', 'give me', 'come up with', 'compose'])} {pick(THINGS)} about {pick(TOPICS)}{pick(TAILS)}",
        lambda: f"{pick(['write', 'draft', 'make me', 'generate'])} {pick(THINGS)}{pick(TAILS)}",
        lambda: f"explain {pick(TOPICS)}{pick(TAILS)}",
        lambda: f"{pick(['list', 'give me', 'name'])} {pick(['three', 'four', 'six', 'eight', 'twenty'])} {pick(['facts', 'ideas', 'tips', 'questions', 'books'])} about {pick(TOPICS)}",
        lambda: f"translate this into {pick(LANGUAGES)}: {pick(SENTENCES)}",
        lambda: f"{pick(['rewrite', 'rephrase', 'shorten'])} this {pick(['as a news headline', 'so it sounds formal', 'like a cowboy would say it', 'in simpler words'])}: {pick(SENTENCES)}",
        lambda: f"{pick(['summarize', 'proofread', 'analyze'])} the {pick(['text below', 'report', 'attached document', 'chapter'])}{pick(TAILS)}",
        lambda: f"answer {pick(['briefly', 'yes or no', 'with a single number', 'in one sentence'])}: {pick(QUESTIONS)}?",
        lambda: f"reply only with the word {pick(['yes', 'okay', 'apple', 'done', 'hello'])}",
        lambda: f"pretend to be {pick(['a doctor', 'my teacher', 'a robot', 'a famous chef'])} and tell me about {pick(TOPICS)}",
        lambda: pick(QUESTIONS),
    ])()
    opening = pick(OPENINGS)
    if text in QUESTIONS:
        return text + "?"
    if opening.endswith(". "):
        text = text[0].upper() + text[1:]
    text = opening + text
    ending = "" if text.endswith("?") else "?" if opening.startswith(("Can", "Could")) else "."
    return text[0].upper() + text[1:] + ending


def typed(generator, clean):
    """The request as someone in a hurry types it."""
    words = [misspell(generator, word) if word.isalpha() and word.islower() and generator.random() < 0.2 else word for word in clean.split(" ")]
    text = " ".join(words)
    if generator.random() < 0.5:
        text = text[0].lower() + text[1:]
    return text.rstrip(".?") if generator.random() < 0.7 else text


def main():
    mix, output = map(pathlib.Path, sys.argv[1:3])
    generator = random.Random(20261223)
    held = {key(line) for line in (pathlib.Path(__file__).parent / "tests/requests.txt").read_text(encoding="utf-8").splitlines()}
    rows = [json.loads(line) for line in mix.read_text(encoding="utf-8").splitlines()]
    generator.shuffle(rows)
    chosen, made = rows[:KEPT], set()
    while len(made) < REQUESTS:
        clean = request(generator)
        noisy = typed(generator, clean)
        if key(clean) not in held and key(noisy) not in held:
            made.add((noisy, clean))
    chosen += [{"input": noisy, "output": clean} for noisy, clean in sorted(made)]
    for row in rows[KEPT:KEPT + PROTECTED]:
        noisy, clean = protect(generator, row["input"], row["output"])
        chosen.append({"input": noisy, "output": clean})
    generator.shuffle(chosen)
    output.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in chosen), encoding="utf-8")
    print(len(chosen), "texts")


if __name__ == "__main__":
    main()
