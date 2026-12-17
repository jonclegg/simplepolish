#!/usr/bin/env bash
# Scores a compiled model bundle on every set, on this Mac, with the app's own code.
#
# Usage: scripts/evaluate-bundle.sh BUNDLE [APPLE_TUNING.json [PYTHON_SPELLING_OUTPUTS.json]]
#
# BUNDLE is the simplepolish-edittagger-v10-compiled folder export_coreml.py writes.
# It prints exact matches on the seven hand-written sets, and the tuning set's
# groups for the whole pipeline. With APPLE_TUNING.json (the guesses file
# combine.py read) it also runs the spelling stage alone on those guesses, the
# run to compare with Python; with PYTHON_SPELLING_OUTPUTS.json it counts the
# outputs whose words differ. The frozen set is never read.
# Outputs and the lists of mismatches are left in a folder it names at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
bundle=$1
apple=${2:-}
python_outputs=${3:-}
work=$(mktemp -d)

swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o "$work/run-english"
swiftc -O -whole-module-optimization Shared/*.swift scripts/evaluate-english.swift -o "$work/evaluate-english"

echo "Hand-written sets (exact matches)"
for suite in scripts/{spelling-development,english-development,sentence-endings,context-spelling}.json scripts/benchmarks/english-{300,250,160}.json; do
    name=$(basename "$suite" .json)
    "$work/evaluate-english" "$bundle" "$suite" > "$work/$name.txt"
    awk -v name="$name" '/^(preserve|repair): /{split($2, part, "/"); right += part[1]; total += part[2]}
        /^Median/{speed = $0} END{printf "  %-22s %3d of %3d   %s\n", name, right, total, speed}' "$work/$name.txt"
done
grep -h "Mac peak" "$work/english-300.txt" | sed 's/^/  /'

tuning=scripts/frozen/spelling-tuning.json
summary() { python3 scripts/frozen/score.py "$1" --cases $tuning | awk '/^[a-z]/{group = $1} /fixed:|left unchanged:/{printf "  %-16s %s %s\n", group, $(NF-1), $NF}'; }
if [[ -n $apple ]]; then
    echo "Tuning set, spelling stage only, with the recorded guesses"
    "$work/run-english" "$bundle" $tuning "$work/tuning-spelling.json" --spelling-only --apple "$apple" | sed 's/^/  /'
    summary "$work/tuning-spelling.json"
    if [[ -n $python_outputs ]]; then
        python3 - "$work/tuning-spelling.json" "$python_outputs" <<'PYTHON'
import json, re, sys
words = lambda text: re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'"))
ours, theirs = (json.load(open(path)) for path in sys.argv[1:3])
print(f"  {sum(words(a) != words(b) for a, b in zip(ours, theirs))} of {len(ours)} outputs differ in their words from Python's")
PYTHON
    fi
fi
echo "Tuning set, whole pipeline, this Mac's spell checker"
"$work/run-english" "$bundle" $tuning "$work/tuning-pipeline.json" | sed 's/^/  /'
summary "$work/tuning-pipeline.json"
echo "Outputs and mismatches: $work"
