"""Experiment: a small scoring network for the decide step, fitted on the tuning set.
Usage: ranker_experiment.py fit TUNING_FEATURES.pickle RANKER.json [hidden] [epochs] | fit2 FIT.pickle[,MORE.pickle] TUNING.pickle RANKER.json hidden epochs | score FEATURES.pickle RANKER.json OUT.json
"""
import sys, json, pickle, math, random, re, pathlib, os
LIMITS = json.loads(os.environ.get("KEPT", "{}"))  # least share of clean text to keep, by group; default is v6's
def enough(kept):
    return all(share >= LIMITS.get(group, combine.CLEAN_KEPT) for group, share in kept.items())
OFF = os.environ.get("OFF", "sound").split(",")  # feature groups to leave out, to see what each adds
BARS = [x / 10 for x in range(-30, 101)]
import torch
sys.path.insert(0, "scripts/training"); import combine

def sounds():
    """The optional sounds-alike numbers need the jellyfish package; they are off unless OFF leaves out "sound"."""
    import jellyfish
    return jellyfish


def shared(a, b):
    """How many letters two words share at the start, up to four."""
    count = 0
    while count < min(len(a), len(b), 4) and a[count] == b[count]:
        count += 1
    return count

def vector(word, cand, entry, rank):
    lp, tw = entry["score"], word["typed_word"]
    typed, c = word["typed"].lower(), cand.lower()
    return [
        (lp if lp is not None else 0.0) / 10, float(lp is None), entry["likeness"],
        float(entry.get("apple") == 0), float(entry.get("apple", 0) > 0), min(entry.get("apple", 8), 8) / 8,
        (entry["common"] or 0.0) / 7, float(entry["common"] is None),
        word["spell_tag"] / 10, word["error_flag"] / 10,
        (tw if tw is not None else 0.0) / 10, float(tw is None),
        float(word["common"] is not None), (word["common"] or 0.0) / 7,
        float(word["model"]), float(word["apple"]),
        len(typed) / 10, (len(c) - len(typed)) / 5, float(typed[:1] == c[:1]), float(typed[-1:] == c[-1:]),
        math.log1p(rank) / 5, ((lp if lp is not None else -12.0) - (tw if tw is not None else -12.0)) / 10,
        float(word["typed"][:1].isupper()), float(sorted(typed) == sorted(c)),
        float(entry.get("near", False)), float(entry.get("model", False)),
        *([] if "blank" in OFF else [(entry["blank"][0] if entry["blank"] else 0.0) / 10, float(entry["blank"] is None), (entry["blank"][1] if entry["blank"] else 7) / 5,
        (word["blank"][0] if word["blank"] else 0.0) / 10, (word["blank"][1] if word["blank"] else 7) / 5,
        ((entry["blank"][0] if entry["blank"] else -12.0) - (word["blank"][0] if word["blank"] else -12.0)) / 10]),
        *([] if "in_place" in OFF else [float("in_place" in entry), *([entry["in_place"][0] / 5, entry["in_place"][1] / 5, (entry["in_place"][2] - word["rest"]) / 5,
                                       (entry["in_place"][0] - word["keep_tag"]) / 5] if "in_place" in entry else [0.0, 0.0, 0.0, 0.0]),
        word["keep_tag"] / 5]),
        *([] if "ends" in OFF else [shared(typed[::-1], c[::-1]) / 4, shared(typed, c) / 4]),
        *([] if "sound" in OFF else [float(sounds().metaphone(typed) == sounds().metaphone(c)), float(sounds().soundex(typed) == sounds().soundex(c)),
                                     sounds().damerau_levenshtein_distance(typed, c) / max(len(c), 1), sounds().jaro_winkler_similarity(typed, c)]),
    ]

RECASED = {}
PIECES = {"n't", "'s", "'re", "'m", "'ve", "'ll", "'d"}

def groups(data):
    """For every looked-at word: (case index, word position, candidates, feature matrix, target index or -1 for keep)."""
    out = []
    for index, (case, row) in enumerate(zip(data["cases"], data["rows"])):
        wanted = {wrong.lower(): right.lower() for wrong, right in case.get("errors", [])}
        for at, word in row["looked_at"].items():
            cands = [(c, e) for c, e in word["candidates"].items() if c.lower() != word["typed"].lower()]
            if not cands: continue
            feats = torch.tensor([vector(word, c, e, r) for r, (c, e) in enumerate(cands)])
            # The typed word with other capitals ("Sunday" for "sunday") is not offered, but if the model
            # finds it likelier than the chosen replacement the word is left for the capitals edit.
            recased = [e["score"] for c, e in word["candidates"].items() if c.lower() == word["typed"].lower() and c != word["typed"] and e["score"] is not None]
            RECASED[id(feats)] = (max(recased) if recased else None, [e["score"] for _, e in cands])
            right = wanted.get(word["typed"].lower())
            target = next((i for i, (c, _) in enumerate(cands) if right and c.lower() == right), -1)
            out.append((index, at, [c for c, _ in cands], feats, target))
    return out

class Net(torch.nn.Module):
    def __init__(self, size, hidden):
        super().__init__()
        self.a, self.b = torch.nn.Linear(size, hidden), torch.nn.Linear(hidden, 1)
    def forward(self, x):
        return self.b(torch.tanh(self.a(x))).squeeze(-1)

class Several(torch.nn.Module):
    """The average of several networks fitted from different starting points."""
    def __init__(self, nets):
        super().__init__(); self.nets = torch.nn.ModuleList(nets)
    def forward(self, x):
        return torch.stack([net(x) for net in self.nets]).mean(0)

class Trees:
    """Boosted trees over the same numbers, to compare with the network."""
    def __init__(self, items):
        from sklearn.ensemble import HistGradientBoostingClassifier
        x = torch.cat([f for *_, f, _ in items]).numpy()
        y = torch.cat([torch.tensor([1.0 if i == target else 0.0 for i in range(len(f))]) for *_, f, target in items]).numpy()
        self.model = HistGradientBoostingClassifier(max_iter=int(os.environ.get("TREES", "200")), learning_rate=0.05, max_leaf_nodes=15, l2_regularization=1.0).fit(x, y)
    def __call__(self, feats):
        return torch.tensor(self.model.decision_function(feats.numpy()), dtype=torch.float32)

def train(items, hidden, epochs, seed=0):
    if os.environ.get("TREES"):
        return Trees(items)
    count = int(os.environ.get("NETS", "1"))
    if count > 1 and seed == 0:
        return Several([train(items, hidden, epochs, seed=number + 1) for number in range(count)])
    torch.manual_seed(seed)
    net = Net(items[0][3].shape[1], hidden); opt = torch.optim.Adam(net.parameters(), lr=0.01, weight_decay=1e-4)
    order = list(range(len(items))); rng = random.Random(seed)
    for epoch in range(epochs):
        rng.shuffle(order)
        for start in range(0, len(order), 64):
            loss = 0
            for i in order[start:start + 64]:
                _, _, _, feats, target = items[i]
                logits = torch.cat([torch.zeros(1), net(feats)])  # option 0 is "keep the typed word"
                loss = loss + torch.nn.functional.cross_entropy(logits[None], torch.tensor([target + 1]))
            opt.zero_grad(); loss.backward(); opt.step()
    return net

def choices(net, items, bar):
    picked = {}
    with torch.no_grad():
        for index, at, cands, feats, _ in items:
            scores = net(feats); best = int(scores.argmax())
            recased, own = RECASED[id(feats)]
            if recased is not None and (own[best] is None or recased > own[best]):
                continue
            if float(scores[best]) > bar: picked[(index, at)] = cands[best]
    return picked

def rates(data, picked, apply_tags):
    fixed, kept = {}, {}; outputs = []
    for index, (case, row) in enumerate(zip(data["cases"], data["rows"])):
        words, tags = list(row["words"]), list(row["tags"])
        for at, word in row["looked_at"].items():
            chosen = picked.get((index, at))
            if chosen:
                words[at] = chosen[0].upper() + chosen[1:] if word["typed"][:1].isupper() and chosen[:1].islower() else chosen
                tags[at] = "$KEEP"
        # Half an edit is not applied: the piece of a contraction ("'s", "n't") is deleted only together with a change to its word.
        for at in range(1, len(tags)):
            if tags[at] == "$DELETE" and words[at].lower() in PIECES and not tags[at - 1].startswith(("$DELETE", "$REPLACE_", "$TRANSFORM_VERB_", "$TRANSFORM_AGREEMENT_")) \
                    and words[at - 1] == row["words"][at - 1]:  # a new capital or an added word is not a change to it
                tags[at] = "$KEEP"
        words = [w for w in apply_tags([words], [tags])[0] if w][1:]
        outputs.append(words)
        joined = re.sub(r" (n't|'(?:s|m|re|ve|ll|d))\b", r"\1", " ".join(words), flags=re.I)
        total = (fixed if case.get("errors") else kept).setdefault(case["group"], [0, 0])
        total[0] += combine.simple_words(joined) == combine.simple_words(case["expected"]); total[1] += 1
    return {k: a / b for k, (a, b) in fixed.items()}, {k: a / b for k, (a, b) in kept.items()}, outputs

def pick_bar(net, items, data, apply_tags, subset=None):
    best = None
    for bar in BARS:
        fixed, kept, _ = rates(data, choices(net, items, bar), apply_tags)
        if enough(kept):
            return bar, fixed, kept
    return None, None, None

if sys.argv[1] == "fit2":
    # fit2 FITTING.pickle[,MORE.pickle] TUNING.pickle RANKER.json hidden epochs: fit on one set, choose the bar on another.
    items = []; offset = 0
    for path in sys.argv[2].split(","):
        part = pickle.load(open(path, "rb"))
        items += [(index + offset, at, cands, feats, target) for index, at, cands, feats, target in groups(part)]
        offset += len(part["cases"])
    tuning = pickle.load(open(sys.argv[3], "rb")); tuning_items = groups(tuning)
    hidden, epochs = int(sys.argv[5]), int(sys.argv[6])
    net = train(items, hidden, epochs)
    bar, fixed, kept = pick_bar(net, tuning_items, tuning, combine.tagger(tuning))
    if bar is None:
        sys.exit("no bar keeps enough clean tuning text unchanged; lower the limits in KEPT")
    print(len(items), "words fitted; on the tuning set: bar", bar, {g: round(v, 3) for g, v in {**fixed, **kept}.items()}, "mean", round(sum(fixed.values()) / len(fixed), 4))
    nets = list(net.nets) if isinstance(net, Several) else [net]
    json.dump({"bar": bar, "nets": [{"a_weight": n.a.weight.tolist(), "a_bias": n.a.bias.tolist(), "b_weight": n.b.weight.tolist(), "b_bias": n.b.bias.tolist()} for n in nets]}, open(sys.argv[4], "w"))
elif sys.argv[1] == "fit":
    data = pickle.load(open(sys.argv[2], "rb")); apply_tags = combine.tagger(data); items = groups(data)
    hidden = int(sys.argv[4]) if len(sys.argv) > 4 else 16
    print(len(items), "words;", sum(t >= 0 for *_, t in items), "with the right word among the candidates")
    EXTRA = [(index + 10 ** 6, at, cands, feats, target) for path in os.environ.get("EXTRA", "").split(",") if path
             for index, at, cands, feats, target in groups(pickle.load(open(path, "rb")))]  # more words to fit on, from another set
    # Honest estimate: fit on half the cases, choose the bar and measure on the other half, both ways.
    for epochs in [int(e) for e in os.environ.get("EPOCHS", "50,100").split(",")]:
        halves = []
        for fold in (0, 1):
            net = train([it for it in items if it[0] % 2 != fold] + EXTRA, hidden, epochs)
            held = [it for it in items if it[0] % 2 == fold]
            sub = {"cases": [c if i % 2 == fold else {"group": "skip", "expected": "", "input": ""} for i, c in enumerate(data["cases"])], "rows": data["rows"]}
            best = None
            for bar in BARS:
                picked = choices(net, held, bar)
                # recompute on this half only
                fx, kp = {}, {}
                words_out = rates(data, picked, apply_tags)[2]
                for i, (case, words) in enumerate(zip(data["cases"], words_out)):
                    if i % 2 != fold: continue
                    joined = re.sub(r" (n't|'(?:s|m|re|ve|ll|d))\b", r"\1", " ".join(words), flags=re.I)
                    t = (fx if case.get("errors") else kp).setdefault(case["group"], [0, 0])
                    t[0] += combine.simple_words(joined) == combine.simple_words(case["expected"]); t[1] += 1
                fx = {g: a / b for g, (a, b) in fx.items()}; kp = {g: a / b for g, (a, b) in kp.items()}
                if enough(kp):
                    best = (bar, fx, kp); break
            halves.append(best)
        ok = [h for h in halves if h]
        if len(ok) == 2:
            avg = {g: (ok[0][1][g] + ok[1][1][g]) / 2 for g in ok[0][1]}
            print(f"epochs {epochs}: held-out halves mean fixed {sum(avg.values())/len(avg):.4f}", {g: round(v, 3) for g, v in avg.items()}, "bars", ok[0][0], ok[1][0], flush=True)
        else:
            print(f"epochs {epochs}: no bar met the clean requirement on a half", flush=True)
    epochs = int(sys.argv[5]) if len(sys.argv) > 5 else 25
    net = train(items, hidden, epochs)
    bar, fixed, kept = pick_bar(net, items, data, apply_tags)
    print("all tuning cases, epochs", epochs, "bar", bar, {g: round(v, 3) for g, v in {**fixed, **kept}.items()}, "mean", round(sum(fixed.values()) / len(fixed), 4))
    nets = list(net.nets) if isinstance(net, Several) else [net]
    json.dump({"bar": bar, "nets": [{"a_weight": n.a.weight.tolist(), "a_bias": n.a.bias.tolist(), "b_weight": n.b.weight.tolist(), "b_bias": n.b.bias.tolist()} for n in nets]}, open(sys.argv[3], "w"))
else:
    data = pickle.load(open(sys.argv[2], "rb")); saved = json.load(open(sys.argv[3])); items = groups(data)
    nets = []
    for weights in saved["nets"]:
        one = Net(len(weights["a_weight"][0]), len(weights["a_bias"]))
        one.a.weight.data, one.a.bias.data = torch.tensor(weights["a_weight"]), torch.tensor(weights["a_bias"])
        one.b.weight.data, one.b.bias.data = torch.tensor(weights["b_weight"]), torch.tensor(weights["b_bias"])
        nets.append(one)
    net = Several(nets)
    if len(sys.argv) > 5:  # also write, for the first cases, every candidate's numbers and score, to check another implementation against
        with torch.no_grad():
            json.dump([{"case": index, "word": at, "typed": data["rows"][index]["looked_at"][at]["typed"],
                        "candidates": [{"word": c, "numbers": [round(x, 5) for x in f.tolist()], "score": round(float(s), 4)} for c, f, s in zip(cands, feats, net(feats))]}
                       for index, at, cands, feats, _ in items if index < 300], open(sys.argv[5], "w"))
    fixed, kept, outputs = rates(data, choices(net, items, saved["bar"]), combine.tagger(data))
    import train as train_module
    json.dump([train_module.join_words(w) for w in outputs], open(sys.argv[4], "w"))
    print({g: round(v, 3) for g, v in {**fixed, **kept}.items()})
