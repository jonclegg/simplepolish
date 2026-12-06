#!/usr/bin/env bash
# Installs the pair: the Mac app into /Applications and the iPhone app onto the
# paired phone named in .buildtail.yml. Both clean text with SimplePolish 2B, asked
# the same way (Shared/CleanupPrompt.swift).
# Usage: ./scripts/install-both.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./Mac/scripts/build-mac.sh --launch
"${BUILDTAIL:-$HOME/dev/buildtail/bin/buildtail}" --repo . --install --launch
