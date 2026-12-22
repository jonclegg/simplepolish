#!/bin/bash
# Turns merged weights into the GGUF the phone would load. Sourced env.sh gives quantize().
#
# Usage: package.sh MERGED_DIRECTORY OUTPUT_PREFIX
#
# Half of E2B is one table, per_layer_token_embd, that is only looked up. It is
# stored in 3 bits so the file stays under half of E4B's 4,977,171,584 bytes.
set -euo pipefail
. ./env.sh
python3 llama.cpp/convert_hf_to_gguf.py $1 --outtype bf16 --outfile $2-bf16.gguf > $2-convert.log 2>&1 || { tail -20 $2-convert.log; exit 1; }
quantize --tensor-type per_layer_token_embd=q3_K --token-embedding-type q6_K $2-bf16.gguf $2-q40.gguf Q4_0 > $2-q40.log 2>&1 || { tail -20 $2-q40.log; exit 1; }
ls -l $2-q40.gguf
