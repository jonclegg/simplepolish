#!/bin/bash
# EC2 user data for a Spot GPU box that runs every candidate Big Polish model
# over the test cases with llama.cpp and copies the outputs to S3 after each
# set. Filled in by launch.sh. The box powers off at its deadline even if
# something hangs, and on finishing.
set -uxo pipefail
store=__STORE__
deadline=__DEADLINE__
llama_tag=__LLAMA_TAG__
models="__MODELS__"
shutdown -h +$(( (deadline - $(date +%s)) / 60 ))

work=/opt/bigpolish
mkdir -p $work/models $work/out && cd $work
aws s3 sync $store/code code --only-show-errors
aws s3 sync $store/out out --only-show-errors
curl -sfL -o llama.tar.gz https://github.com/ggml-org/llama.cpp/releases/download/$llama_tag/llama-$llama_tag-bin-ubuntu-cuda-12.8-x64.tar.gz
curl -sfL -o cudart.tar.gz https://github.com/ggml-org/llama.cpp/releases/download/$llama_tag/cudart-llama-$llama_tag-bin-ubuntu-cuda-12.8-x64.tar.gz
mkdir llama && tar -xzf llama.tar.gz -C llama && tar -xzf cudart.tar.gz -C llama
server=$(find llama -name llama-server -type f | head -1)
# The CUDA runtime from the cudart archive sits in its own folder; every folder with libraries goes on the path.
export LD_LIBRARY_PATH=$(find $work/llama -name "*.so*" -exec dirname {} \; | sort -u | tr '\n' ':')${LD_LIBRARY_PATH:-}
nvidia-smi > out/nvidia-smi.txt 2>&1
$server --list-devices > out/devices.txt 2>&1
if ! grep -q CUDA0 out/devices.txt; then
  echo "llama.cpp found no CUDA GPU" > out/failed.txt
  aws s3 sync out $store/out --only-show-errors
  shutdown -h now
  exit 1
fi
# Progress reaches S3 every two minutes, so a lost or stuck box shows how far it got.
(while sleep 120; do aws s3 sync out $store/out --only-show-errors --exclude "*.gguf"; done) &
cases=""
for file in code/cases/*.json; do cases="$cases --cases $(basename $file .json)=$file"; done

for spec in $models; do
  name=${spec%%=*} url=${spec#*=}
  curl -sfL -o models/$name.gguf "$url" || { echo "download failed: $url" > out/$name-failed.txt; continue; }
  $server -m models/$name.gguf --port 8080 --host 127.0.0.1 --parallel 16 --ctx-size 32768 \
    --gpu-layers 999 --flash-attn on --no-webui > out/$name-server.log 2>&1 &
  pid=$!
  for attempt in $(seq 1 180); do curl -sf http://127.0.0.1:8080/health && break; kill -0 $pid || break; sleep 2; done
  if ! curl -sf http://127.0.0.1:8080/health; then
    echo "llama-server did not start for $name" > out/$name-failed.txt
    aws s3 sync out $store/out --only-show-errors
    continue
  fi
  python3 code/evaluate.py --server http://127.0.0.1:8080 --out out/$name $cases > out/$name-evaluate.log 2>&1
  kill $pid; wait $pid
  rm -f models/$name.gguf
  aws s3 sync out $store/out --only-show-errors
done
echo done | aws s3 cp - $store/done.txt
shutdown -h now
