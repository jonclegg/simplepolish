#!/usr/bin/env bash
# Installs the pair: the Mac app into /Applications and the iPhone app onto the
# paired phone named in .buildtail.yml. Both share the Gemma-3 prompt and
# spell-checker hints in Shared/CleanupPrompt.swift (SimplePolish 4B on Mac,
# SimplePolish 120M on iPhone).
# Usage: ./scripts/install-both.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./Mac/scripts/build-mac.sh --launch
"${BUILDTAIL:-$HOME/dev/buildtail/bin/buildtail}" --repo . --install --launch
