"""Puts links, numbers, code names and file names into training sentences, to be kept as typed."""
import string

SYLLABLES = "ba co da el fi gra ho in jo ka lu mer no pro ra ser ta uni ver wex yo zen app dev log sys net".split()
WORDS = ("settings profile account receive separate calendar message customer address document library environment "
         "payment schedule response request button service manager history reference category template success").split()
CARRIERS = ["{} is what I ment", "I think its {}", "see {}", "can you check {}", "it is under {} now", "{} dont work", "please use {}",
            "I got this from {}", "look at {} first", "we changed it to {}", "the problem is with {}", "{} is the right one"]
FIXED = ["{} is what I meant.", "I think it's {}.", "See {}.", "Can you check {}?", "It is under {} now.", "{} doesn't work.", "Please use {}.",
         "I got this from {}.", "Look at {} first.", "We changed it to {}.", "The problem is with {}.", "{} is the right one."]


def misspell(generator, word):
    """The word, often with two letters swapped or one missing."""
    if len(word) < 5 or generator.random() < 0.4:
        return word
    place = generator.randrange(1, len(word) - 2)
    if generator.random() < 0.6:
        return word[:place] + word[place + 1] + word[place] + word[place + 2:]
    return word[:place] + word[place + 1:]


def token(generator):
    word = lambda: misspell(generator, generator.choice(WORDS))
    name = lambda: "".join(generator.choices(SYLLABLES, k=generator.randint(2, 3)))
    digits = lambda count: "".join(generator.choices(string.digits, k=count))
    letters = lambda count: "".join(generator.choices(string.ascii_uppercase, k=count))
    end = generator.choice(["com", "io", "org", "dev", "net", "co.uk"])
    return generator.choice([
        lambda: f"https://{name()}.{end}/{word()}/{word()}",
        lambda: f"https://www.{name()}.{end}/{word()}?{word()}={digits(2)}",
        lambda: f"{name()}.{end}/{word()}",
        lambda: f"http://{name()}:{digits(4)}/{word()}",
        lambda: f"{word()}.{name()}@{name()}.{end}",
        lambda: f"/{name()}/{word()}/{word()}.{generator.choice(['txt', 'py', 'json', 'log'])}",
        lambda: f"{word()}_{word()}",
        lambda: f"{word()}{word().capitalize()}()",
        lambda: f"{word().capitalize()}{word().capitalize()}",
        lambda: f"{word().upper()}_{word().upper()}={digits(1)}",
        lambda: f"{word()}-{digits(1)}.{generator.choice(['pdf', 'docx', 'xlsx', 'png'])}",
        lambda: f"--{word()}-{name()}",
        lambda: f"@{name()}_{word()}",
        lambda: f"{name()}-{word()}",
        lambda: f"{letters(3)}-{digits(4)}",
        lambda: f"${generator.randint(1, 99)},{digits(3)}.{digits(2)}",
        lambda: f"{digits(3)}-{digits(3)}-{digits(4)}",
        lambda: f"{generator.randint(1, 12)}/{generator.randint(1, 28)}/20{generator.randint(10, 29)}",
        lambda: f"{generator.randint(0, 30)}.{generator.randint(0, 30)}.{generator.randint(0, 9)}",
        lambda: letters(2) + digits(6),
    ])()


def protect(generator, noisy, clean):
    """A pair with a mistake to fix and a token to keep, either in its own short sentence or beside the pair."""
    kept = token(generator)
    if generator.random() < 0.4:
        place = generator.randrange(len(CARRIERS))
        extra, fixed = CARRIERS[place].format(kept), FIXED[place].format(kept)
        return f"{noisy} {extra}", f"{clean} {fixed}"
    lead = generator.choice(["{}: ", "In {}: ", "Re {} - ", "[{}] "])
    return lead.format(kept) + noisy, lead.format(kept) + clean
