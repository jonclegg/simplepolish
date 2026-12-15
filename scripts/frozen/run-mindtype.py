"""Runs a MindType tagger (ONNX) over the frozen set. My own inference code:
the publisher ships no reference code, so the word splitting, [BOS] and
first-piece labelling here are inferred from the model card and a probe."""
import difflib, json, re, sys
import numpy as np, onnxruntime as ort
from tokenizers import Tokenizer

d, cases_path, out_path = sys.argv[1:4]
opts = dict(a.split("=") for a in sys.argv[4:])
keep_bias = float(opts.get("keep_bias", 2.0)); passes = int(opts.get("passes", 3))
guard = opts.get("guard", "1") == "1"; prefix = opts.get("prefix", "0") == "1"; limit = int(opts.get("limit", 0))
tok = Tokenizer.from_file(f"{d}/tokenizer.json")
labels = json.load(open(f"{d}/labels.json"))
plausible = set(json.load(open(f"{d}/plausible_pairs.json")))
sess = ort.InferenceSession(f"{d}/onnx/mindtype_tagger.onnx")
keep = labels.index("KEEP")
protected = re.compile(r"\d|@|://|^[A-Z][a-z]+$")

def split(text):
    return re.findall(r"[\w'’@:/+-]+(?:\.[\w/-]+)*|[^\w\s]", text)

def join(words):
    text = " ".join(words)
    return re.sub(r"\s+([.,!?;:])", r"\1", text)

def one_pass(words):
    text = (" " if prefix else "") + " ".join(words)
    enc = tok.encode(text)
    ids = [1] + enc.ids[:158]
    logits = sess.run(None, {"ids": np.array([ids], dtype=np.int64), "mask": np.ones((1, len(ids)), dtype=np.int64)})[0][0]
    logits[:, keep] += keep_bias
    starts, position = [], 0
    for index, (start, end) in enumerate(enc.offsets[:158]):
        token_text = text[start:end]
        if index == 0 or text[max(start - 1, 0)] == " " or token_text.startswith(" "):
            starts.append(index + 1)
    if len(starts) != len(words): return words
    result = []
    for word, at in zip(words, starts):
        label = labels[int(logits[at].argmax())]
        if label == "KEEP": result.append(word)
        elif label == "DELETE":
            if guard and protected.search(word): result.append(word)
        elif label == "$CASE_CAP": result.append(word[:1].upper() + word[1:])
        elif label == "$CASE_LOW": result.append(word.lower())
        elif label == "$CASE_UP": result.append(word.upper())
        elif label.startswith("APPEND_"): result += [word, label[7:]]
        else:
            new = label[8:]
            close = difflib.SequenceMatcher(None, word.lower(), new.lower()).ratio() >= 0.5
            ok = not guard or (f"{word.lower()}→{new.lower()}" in plausible or close) and not (protected.search(word) and word[0].isupper() and not close)
            result.append(new if ok else word)
    return result

cases = json.load(open(cases_path))
if limit: cases = cases[::max(1, len(cases) // limit)]
outputs = []
for case in cases:
    words = split(case["input"])
    for _ in range(passes):
        new = one_pass(words)
        if new == words: break
        words = new
    outputs.append(join(words))
json.dump(outputs, open(out_path, "w"))
if limit: json.dump(cases, open(out_path + ".cases", "w"))
