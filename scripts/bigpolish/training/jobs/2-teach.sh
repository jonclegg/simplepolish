# Job 2: Gemma 4 26B corrects data/teach.json. 7,500 texts take about 55 minutes on an L4.
. ./env.sh; . code/score_job.sh
fetch gemma26.gguf unsloth/gemma-4-26B-A4B-it-GGUF/resolve/main/gemma-4-26B-A4B-it-UD-Q4_K_M.gguf
aws s3 sync $STORE/taught taught --only-show-errors
serve gemma26.gguf 24
{ set +x; while sleep 60; do aws s3 sync taught $STORE/taught --exact-timestamps --only-show-errors; done; } & copying=$!
python3 code/evaluate.py --server http://127.0.0.1:8080 --out taught --prompt code/teacher-prompt.txt --cases teach=data/teach.json --parallel 24
kill $copying
aws s3 sync taught $STORE/taught --only-show-errors
