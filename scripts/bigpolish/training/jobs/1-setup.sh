# Job 1: the training packages, llama.cpp, and today's model to compare with.
aws s3 sync $STORE/data data --only-show-errors
pip install -q 'transformers>=5.10.1' 'peft>=0.19.0' gguf huggingface_hub accelerate sentencepiece
# The machine image's transformer_engine is broken, and peft fails if it is there.
pip uninstall -q -y transformer_engine transformer-engine-torch transformer-engine-cu12 || true
python3 -c "import torch, transformers, peft; print(torch.__version__, transformers.__version__, peft.__version__)"
tag=b13468
git clone -q --depth 1 -b $tag https://github.com/ggml-org/llama.cpp
mkdir -p llama
for archive in llama cudart-llama; do
  curl -sfL https://github.com/ggml-org/llama.cpp/releases/download/$tag/$archive-$tag-bin-ubuntu-cuda-12.8-x64.tar.gz | tar -xz -C llama
done
# The release needs a newer Linux than the machine image, so it runs in a container.
cat > Dockerfile <<'X'
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y -q libgomp1 curl libssl3 && rm -rf /var/lib/apt/lists/*
X
docker build -q -t llama .
cat > env.sh <<'X'
programs=$(dirname $(find $WORK/llama -name llama-server -type f | head -1))
cuda=$(dirname $(find $WORK/llama -name "libcudart.so*" | head -1))
box() { docker run --rm --gpus all --network host -v $WORK:$WORK -w $WORK -e LD_LIBRARY_PATH=$programs:$cuda "$@"; }
quantize() { box llama $programs/llama-quantize "$@"; }
serve() {
  box -d --name server llama $programs/llama-server -m $1 --port 8080 --parallel 24 --ctx-size 49152 --gpu-layers 999 --flash-attn on --no-webui
  for attempt in $(seq 240); do curl -sf http://127.0.0.1:8080/health > /dev/null && return 0; sleep 1; done
  docker logs server | tail -20
  return 1
}
stop() { docker kill server; sleep 3; }
cases() { for file in $1/*.json; do echo --cases $(basename $file .json)=$file; done; }
X
curl -sfL -o e4b.gguf https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/resolve/bfc15c382204943c3a8fff0c750b94ae2364d7a3/gemma-4-E4B-it-Q4_K_M.gguf
