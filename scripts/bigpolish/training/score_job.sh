# Sourced by the scoring job: serving one model at a time, and answering a set of tests with it.
serve() {
  docker rm -f server > /dev/null 2>&1 || true
  docker run -d --name server --gpus all --network host -v $WORK:$WORK -w $WORK -e LD_LIBRARY_PATH=$programs:$cuda \
    llama $programs/llama-server -m $1 --port 8080 --parallel ${2:-16} --ctx-size 24576 --gpu-layers 999 --flash-attn on --no-webui
  for attempt in $(seq 400); do
    curl -sf http://127.0.0.1:8080/health > /dev/null && return 0
    [ "$(docker inspect -f '{{.State.Running}}' server)" = true ] || break
    sleep 1
  done
  docker logs server 2>&1 | tail -30
  return 1
}
answer() { python3 code/evaluate.py --server http://127.0.0.1:8080 --out "$@" --parallel 16; }
fetch() { [ -e $1 ] || curl -sfL --retry 3 -o $1 https://huggingface.co/$2; }
