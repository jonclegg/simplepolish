"""Public, synthetic English contrasts. Each example labels one word in context."""

from dataclasses import dataclass
from itertools import product
from random import Random


@dataclass(frozen=True)
class Example:
    words: tuple[str, ...]
    position: int
    decision: str
    positive: bool


def example(template, value, decision, positive):
    before, after = template.split("@")
    words = tuple(before.split() + value.split() + after.split())
    return Example(words, len(before.split()), decision, positive)


def names(validation):
    if validation:
        people = "dawn april brad bridget cliff joy chase hunter matt faith river casey rani".split()
        frames = [
            "Was @ expecting a parcel ?", "Please introduce me to @ .", "My neighbour @ works nights .",
            "We should invite @ for supper .", "I can ask @ about this .", "Both @ and Oscar came .",
        ]
        places = "victoria orange mobile bath perth hollywood boston warsaw".split()
        trips = ["My parents settled in @ .", "The train leaves @ at eight .", "Our flight to @ was late ."]
    else:
        people = (
            "pat robin taylor amber victor jade paige summer autumn pearl miles mason carter "
            "sky brook frank grant flo harper ann parker sage penny hope lily rich ray drew bell ben "
            "bill dean joyce leslie max tom john mark may grace will rose sue jack gayle dustin dale "
            "alice lucas ali kim sam jordan lee mei fatima ash clay jules gail sonny lou di charlie "
            "shawn jamal nora june ruth holly aprilyn devin hugo violet sunny hazel rob sandy"
        ).split()
        frames = [
            "I met @ after class .", "Did you ask @ to bring lunch ?", "Can @ come too ?",
            "Tell @ I called .", "Get @ on the phone .", "My friend @ will be there .",
            "I saw @ on my way home .", "The new manager is @ .", "Please call @ tonight .",
            "Give it to @ tomorrow .", "Do you have time to meet @ ?", "Could you email @ for me ?",
            "They asked @ about the meeting .", "Can you see if @ is ready ?", "We heard @ was ill .",
            "Please let @ know .", "We sent @ a message .", "I spoke to @ yesterday .",
            "Did @ say anything ?", "I think @ needs a ride .", "I am waiting for @ to arrive .",
            "Send the notes to @ .", "She said @ has my number .", "I asked @ to call Maya .",
            "I asked Rita to call @ after work .", "Can you ask Noor if @ is free ?",
            "Sam and @ are coming to dinner .", "Can @ pick up the kids ?", "Thanks , @ .",
            "Mr @ will be here soon .", "Her surname is @ .", "Have you heard from @ yet ?",
            "My sister @ is running late .", "This is for @ and Mo .", "Has anyone seen @ ?",
        ]
        places = (
            "turkey china jordan wales georgia reading nice manchester bristol portland leeds "
            "dover austin hull rome paris denver sydney leicester washington springfield "
            "tokyo toronto durham liverpool kingston phoenix delhi cork lagos cardiff "
            "newark bend derby boulder hope concord providence "
            "marathon savannah independence gulfport fairfield buffalo lincoln stockton"
        ).split()
        trips = [
            "They live in @ .", "We flew from @ to Rome .", "I went to @ last week .",
            "The plane landed in @ yesterday .", "She works in @ now .", "Our hotel in @ was great .",
            "We drove through @ .", "They are moving to @ next year .", "Can we meet in @ on Friday ?",
            "We took the train from @ .", "He grew up near @ .", "We flew from Paris to @ .",
            "It is the best place in @ .", "Is the weather good in @ ?", "I am visiting @ this month .",
            "We flew from @ to berlin .", "We flew from cork to @ .", "I stopped in @ for lunch .",
            "We went from @ to paris .", "They travelled from bristol to @ .",
        ]
    for frame, person in product(frames, people):
        yield example(frame, person, "name", True)
    for frame, place in product(trips, places):
        yield example(frame, place, "name", True)


def ordinary(validation):
    contrasts = (
        ["The @ was just breaking .|dawn", "We had to @ the dog .|chase",
         "My garden has a small @ .|brook", "They live by a @ .|river",
         "The answer is @ .|nice", "We went to the @ .|bath", "I can @ it .|mark"]
        if validation else [
            "She @ from her seat .|rose", "Please @ your answer .|mark", "We @ be late .|may",
            "The view is @ .|nice", "I like @ books .|reading", "She @ come soon .|will",
            "We @ him every day .|call", "Do you @ a hand ?|need", "I @ you get well .|hope",
            "We should @ the request .|grant", "The sky is @ .|blue", "I need a @ .|lift",
            "Please @ the trail .|follow", "It was @ of you to visit .|nice",
            "Can you ask for @ ?|help", "Could you call me @ ?|later", "I am @ to see you .|happy",
            "Please send it to @ .|everyone", "I asked @ to go home .|them", "He was @ a story .|reading",
            "We flew from @ to west .|east", "I will go to @ .|work", "We met at @ .|school",
            "They live in @ .|town", "The @ is cold today .|weather", "She said @ was fine .|it",
            "I saw @ on the street .|someone", "She arrived in @ .|spring", "It looks @ .|great",
            "It has been a @ day .|long", "We had @ for lunch .|turkey", "Are you @ yet ?|ready",
            "I asked @ the package was here .|if", "The @ was expensive .|bill",
            "He walked for @ .|miles", "You need to @ the door .|close", "We ate an @ .|apple",
        ]
    )
    for contrast in contrasts:
        frame, word = contrast.split("|")
        yield example(frame, word, "name", False)


def restarts(validation, random):
    groups = [
        ("Please make that @ .", "eleven twelve fifteen seventeen"),
        ("Give the envelope to @ tomorrow .", "Ann Omar Ava Peter"),
        ("We are leaving on @ .", "Thursday Sunday Wednesday"),
        ("I would prefer the @ shirt .", "purple pink orange"),
    ] if validation else [
        ("Book a table for @ people .", "three four seven nine ten"),
        ("We need @ more chairs .", "two four eight six one"),
        ("I bought @ tickets .", "two three five eight ten"),
        ("Meet us at @ tomorrow .", "six seven ten noon midnight"),
        ("See you at @ .", "5 9 11 8 7 10"),
        ("It will be @ pounds .", "20 30 35 50 60 40"),
        ("Let us move the call to @ morning .", "Monday Tuesday Friday Saturday"),
        ("I will arrive on @ .", "Friday Monday Saturday Tuesday"),
        ("I will come back in @ .", "June September March July"),
        ("Please send it to @ .", "Noor Jordan Chris Pat Ravi"),
        ("Tell @ to call me .", "Alex Jane Ben Ali Lee"),
        ("I talked to @ this morning .", "Beth James Kate Dave Maya"),
        ("The flight goes to @ .", "Berlin Madrid London Paris Rome"),
        ("She wanted the @ one .", "red green yellow black white blue"),
        ("Take the @ exit .", "first second third fourth"),
        ("Turn @ at the light .", "left right"),
    ]
    cues = ["sorry", "no wait", "I mean", "actually", "no , I mean"]
    for frame, choices in groups:
        for first, second, cue in product(choices.split(), choices.split(), cues):
            if first == second:
                continue
            for separator in (" , ", " "):
                if cue != "actually" or (separator == " , " and not first.istitle()):
                    yield example(frame, separator.join((first, cue, second)), "restart", True)
            if cue != "actually" or not first.istitle():
                yield example(frame, f"{first} , {cue} {second}", "restart", True)
            yield example(frame, random.choice([f"{first} or {second}", f"{first} and {second}"]), "restart", False)
            yield example(frame, first, "restart", False)
    negatives = [
        "I am @ sorry for the delay .", "Is @ actually working today ?", "Did @ actually call you ?",
        "Call @ , I mean it .", "Please ask @ , sorry to bother you .", "I owe @ an apology .",
        "Did @ actually win ?", "I saw @ , I mean the person from work .",
        "Was @ actually there ?", "Give it to @ , no one else .", "I paid @ , rather than waiting .",
        "Meet @ , sorry I forgot to tell you .", "Do you think @ actually knows ?",
        "Please call @ , I mean right now .", "I said @ , no need to rush .",
        "I saw @ , actually it was yesterday .", "Ask @ , no wait for the others .",
        "I chose @ , rather than the other one .", "Please help @ , I mean if you can .",
    ]
    for frame, word in product(negatives, ("Ella Omar Wednesday eleven" if validation else
                                            "Chris Sara Tom John Lee Ben Friday Monday five three red blue").split()):
        if validation:
            frame = "Yesterday , " + frame
        yield example(frame, word, "restart", False)
    # Both alternatives match the same type, but these are comparisons or
    # definitions, not requests to drop a previous value.
    definitions = [
        "Here by @ I mean {other} on your calendar .",
        "Whenever I say @ , I mean {other} for you .",
        "Was @ actually {other} in this example ?",
    ] if validation else [
        "By @ I mean {other} where you live .", "When I say @ , I mean {other} in the example .",
        "Does @ actually mean {other} ?", "Is @ actually {other} in this story ?",
        "By @ , I mean {other} on your clock .", "When I write @ I mean {other} here .",
    ]
    for _, choices in groups:
        for first, second, frame in product(choices.split(), choices.split(), definitions):
            if first != second:
                yield example(frame.format(other=second), first, "restart", False)


def preservation(validation, random):
    nouns = (
        "kettle station bird hotel wheel rose child counter tram playground cafe orange garden "
        "market football laptop dinner bowl helmet badge tree train wall movie building spoon dog"
        if validation else
        "boat shop store doctor nurse teacher plan list job song room show ball cat game bank school "
        "price flower rabbit table roof office watch clock chair cup van taxi garden seat floor holiday "
        "phone device light book camera bag fridge library shoe car place beach picture boy girl bus "
        "tree paint plant river train key poster coach person restaurant computer school ticket jacket "
        "bike shirt bag suitcase park box letter package address park pencil report apple idea flight "
        "motor bus driver novel dress road bottle road club car window meal notice file friend bicycle "
        "account password umbrella message photo map route centre picture delivery platform calendar "
        "telephone morning project schedule contract wallet weather paper proposal blanket sandwich"
    )
    regional = (
        "bakkie makan brolly jandals roti arvo rickshaw singlet chemist bonnet"
        if validation else
        "chippy footy dodger chai lassi tiffin dal chapati bhaji ute jumper brekkie loo biscuit pram "
        "trolley lorry milkman takeaway toque poutine toonie petrol boot pavement queue knapsack "
        "rubbish sweetcorn courgette aubergine pyjamas theatre yoghurt flat lift biscuit crisps "
        "favourite neighbour colour centre kerb nappy dunny servo geyser supper bodega soda stoop "
        "windcheater robot aubergine veranda schnitzel hummus dumpling samosa bagel pierogi pizza "
        "sari shawl parka beanie jumper cardigan paratha sari chilli masala taco mango naan"
    )
    frames = ["I noticed the @ today .", "This @ is mine .", "We could not find the @ .",
              "Can you describe the @ ?", "That @ was beautiful ."] if validation else [
        "The @ is here .", "I saw the @ earlier .", "Look at that @ .", "I left my @ at home .",
        "There is a @ outside .", "That @ was expensive .", "The @ is starting to fade .",
        "Her @ has arrived .", "The @ was not ready .", "They need a new @ .", "Where is my @ ?",
        "Please check the @ for me .", "My @ broke yesterday .", "It was the last @ .",
        "We talked about the @ .", "Could you bring the @ ?", "Did you see the @ ?",
        "I like the @ here .", "I will take the @ with me .", "Do we have enough @ for everyone ?",
    ]
    for word, frame in product(sorted(set((nouns + " " + regional).split())), frames):
        yield example(frame, word, "preserve", True)
        index = random.randrange(1, len(word) - 1)
        before, letter, after = word[:index], word[index], word[index + 1:]
        typo = random.choice([before + after, before + letter * 2 + after,
                              before + after[0] + letter + after[1:]])
        if typo != word:
            yield example(frame, typo, "preserve", False)
        if word in nouns.split():
            mismatch = "We bought six @ yesterday ." if validation else random.choice(
                ["We need three @ .", "I have two @ .", "They bought many @ .", "These @ are new ."])
            yield example(mismatch, word, "preserve", False)


def examples(validation):
    random = Random(912 + int(validation))
    rows = list(names(validation)) + list(ordinary(validation)) + list(restarts(validation, random))
    rows.extend(preservation(validation, random))
    # Sample ordinary words in varied positions, not only the marked slot.
    for row in list(rows):
        if row.decision == "preserve":
            rows.append(Example(row.words, row.position, "name", False))
        if row.decision == "name" and row.positive:
            continue
        candidates = [index for index, word in enumerate(row.words)
                      if index != row.position and word.isalpha() and word.islower()]
        if candidates:
            rows.append(Example(row.words, random.choice(candidates), "name", False))
    rows = list(dict.fromkeys(rows))
    random.shuffle(rows)
    return rows
