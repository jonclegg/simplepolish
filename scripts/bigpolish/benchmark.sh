#!/bin/bash
# Times Big Polish on this Mac with the app's own code and llama.cpp library.
#
# Usage: scripts/bigpolish/benchmark.sh FRAMEWORK_DIR MODEL.gguf CASES.json OUTPUTS.json gpu|cpu CASES_PER_TEXT TEXTS
#
# FRAMEWORK_DIR is the macOS folder of the unpacked llama.xcframework that
# Packages/LlamaCpp/Package.swift downloads (llama.xcframework/macos-arm64_x86_64).
set -euo pipefail
cd "$(dirname "$0")/../.."
frameworks=$1
shift
binary=$(mktemp -d)/benchmark
shared="Shared/AppGroup.swift Shared/Paragraphs.swift Shared/Fillers.swift"
swiftc -O -whole-module-optimization -parse-as-library -enable-bare-slash-regex -F "$frameworks" -framework llama -Xlinker -rpath -Xlinker "$frameworks" \
  $shared App/{BigPolish,ProtectedText,LlamaRunner,AnswerGuesser,FileDownload}.swift scripts/bigpolish/benchmark.swift -o "$binary"
"$binary" "$@"
