#!/bin/bash
# Runs on the LLM fine-tuning spot GPU box when it boots.
# launch_llm.sh substitutes __PLACEHOLDERS__.
set -euxo pipefail
STORE=__STORE__
DATA=__DATA__
HC3_DATA_PREFIX=__HC3_DATA_PREFIX__
EXTRA_CODE_PREFIX=__EXTRA_CODE_PREFIX__
DEADLINE=__DEADLINE__
TRAIN_ARGUMENTS="__TRAIN_ARGUMENTS__"

minutes=$(( (DEADLINE - $(date +%s)) / 60 + 10 ))
if [ "$minutes" -le 10 ]; then shutdown -h now; fi
shutdown -h +"$minutes"

mkdir -p /mnt/work && chown ubuntu:ubuntu /mnt/work
if [ "$(awk '/MemTotal/ {print int($2/1048576)}' /proc/meminfo)" -lt 28 ] && [ ! -f /mnt/swapfile ]; then
  fallocate -l 24G /mnt/swapfile && chmod 600 /mnt/swapfile && mkswap /mnt/swapfile && swapon /mnt/swapfile
fi
log=/mnt/work/run-$(date +%s).log
(while true; do sleep 60; aws s3 cp "$log" "$STORE/logs/$(basename "$log")" --only-show-errors || true; done) &

finish() {
  echo "$1" | tee -a "$log"
  aws s3 cp "$log" "$STORE/logs/$(basename "$log")" --only-show-errors || true
  shutdown -h now
  exit 0
}
if aws s3 ls "$STORE/done.json"; then finish "already finished"; fi
if aws s3 ls "$STORE/failed.txt"; then finish "earlier machine failed; see failed.txt"; fi

if ! command -v cmake >/dev/null 2>&1; then
  apt-get update -qq && apt-get install -y -qq cmake build-essential
fi

status=0
su - ubuntu -c "
set -euxo pipefail
exec > >(tee -a $log) 2>&1
source /opt/pytorch/bin/activate
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
pip install -q 'transformers==4.57.3' 'peft>=0.15.0' safetensors huggingface_hub numpy sentencepiece protobuf gguf
cd /mnt/work
aws s3 sync $STORE/code/ code/ --only-show-errors
aws s3 cp $DATA/pairs.jsonl.gz - | gunzip > pairs.jsonl
aws s3 cp $HC3_DATA_PREFIX/c4-pairs-30m.jsonl.gz - | gunzip > c4-pairs.jsonl
aws s3 cp $HC3_DATA_PREFIX/realword-pairs.jsonl.gz - | gunzip > realword-pairs.jsonl
aws s3 cp $EXTRA_CODE_PREFIX/grammar-pairs.jsonl . --only-show-errors
aws s3 cp $EXTRA_CODE_PREFIX/informal-pairs.jsonl . --only-show-errors
aws s3 cp $EXTRA_CODE_PREFIX/scripts/frozen/grammar-tuning.json code/scripts/frozen/grammar-tuning.json --only-show-errors

python3 -u code/scripts/training/train_llm.py \
  --work /mnt/work \
  --store $STORE \
  --workers \$(( \$(nproc) > 2 ? \$(nproc) - 2 : 1 )) \
  --merge-out /mnt/work/merged-hf \
  $TRAIN_ARGUMENTS

# Convert merged BF16 HuggingFace model to Q4_K_M GGUF and upload to S3.
if [ ! -d /mnt/work/llama.cpp ]; then
  git clone --depth 1 https://github.com/ggml-org/llama.cpp.git /mnt/work/llama.cpp
fi
PYTHONPATH=/mnt/work/llama.cpp/gguf-py python3 -u /mnt/work/llama.cpp/convert_hf_to_gguf.py /mnt/work/merged-hf \
  --outfile /mnt/work/model-f16.gguf \
  --outtype bf16
cmake -S /mnt/work/llama.cpp -B /mnt/work/llama.cpp/build -DGGML_CUDA=OFF -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
cmake --build /mnt/work/llama.cpp/build --target llama-quantize -j \$(nproc)
/mnt/work/llama.cpp/build/bin/llama-quantize /mnt/work/model-f16.gguf /mnt/work/simplepolish-qwen3-4b-q4_k_m.gguf Q4_K_M
aws s3 cp /mnt/work/simplepolish-qwen3-4b-q4_k_m.gguf $STORE/final/simplepolish-qwen3-4b-q4_k_m.gguf --only-show-errors
sha256sum /mnt/work/simplepolish-qwen3-4b-q4_k_m.gguf > /mnt/work/gguf-sha256.txt
aws s3 cp /mnt/work/gguf-sha256.txt $STORE/final/gguf-sha256.txt --only-show-errors
printf '{\"status\":\"done\"}\n' > /mnt/work/done.json
aws s3 cp /mnt/work/done.json $STORE/done.json --only-show-errors
" || status=$?

if [ "$status" -eq 0 ]; then finish "finished"; fi
if [ "$status" -eq 75 ]; then finish "reclaimed; state is saved"; fi
tail -80 "$log" > /mnt/work/failed.txt
aws s3 cp /mnt/work/failed.txt "$STORE/failed.txt" --only-show-errors
finish "failed with status $status"
